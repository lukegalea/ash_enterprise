defmodule AshEnterprise.SerialFilesGuardTest do
  @moduledoc """
  Keeps the async suite async. The serial phase is nearly all of this suite's wall clock, so:

    * an async file writes no node-global state (`ScopedEnv.Guard.global_writes/2`);
    * nor does it through a helper: a function under `test/support` that writes node-global
      state, itself or through another helper, is on `@helper_write_allow` with what it writes,
      and no async file calls it;
    * a new serial file is refused unless it is on `test/serial_files.txt` or says, in a comment
      within 4 lines above `async: false`, which global resource forces it.

  Plain file reads, no database.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Test.HelperWrites

  @this_file "test/ash_enterprise/serial_files_guard_test.exs"
  @seed "test/serial_files.txt"

  # Async files that still write global state today. Each should move to ScopedEnv.Test (or turn
  # serial with a reason) and leave this list.
  @global_write_allow [
    "test/ash_enterprise/canonical/conversation_reads_test.exs",
    "test/ash_enterprise/mdm/llm_proposer_test.exs",
    "test/mix/changed_tests_test.exs"
  ]

  # Helpers under test/support that write node-global state (the calls `ScopedEnv.Guard.needles/0`
  # lists), directly or through another helper, and what each writes. Only serial files may call
  # them. A new one fails until it is listed; better, make it write through `ScopedEnv.Test`.
  @helper_write_allow %{
    {AshEnterprise.Durability, :subscribe_jobs} =>
      "a telemetry handler for every Oban job outcome on the node",
    {AshEnterprise.Durability.Gate, :open} => "a named gate and its telemetry handlers",
    {AshEnterprise.Planning.TestKit, :model_dir!} =>
      "config :ash_enterprise, :planning_model_dir",
    {AshEnterprise.Planning.TestKit, :world!} => "model_dir!/1",
    {AshEnterprise.SystemOne.Support, :put_family!} => "config :ash_judgments, :families",
    {AshEnterprise.SystemOne.TestSupport.FakeReqLLM, :queue_replies} =>
      "the node's one fake model reply queue",
    {AshEnterprise.SystemOne.TestSupport.FakeReqLLM, :clear_replies} =>
      "the node's one fake model reply queue",
    {AshEnterprise.SystemOne.TestSupport.FakeReqLLM, :evaluate} =>
      "pops the node's one fake model reply queue",
    {AshEnterprise.SystemOne.TestSupport.PartlyFailingReqLLM, :evaluate} =>
      "FakeReqLLM.evaluate/3",
    {AshEnterprise.Test.AssistantFixtures, :in_zone!} =>
      "config :ash_enterprise, :ai, ZoneAdmission and AgentRuntime",
    {AshEnterprise.Test.Execution.Runs, :in_zone!} => "AssistantFixtures.in_zone!/1",
    {AshEnterprise.Test.CommitmentFixtures, :scripted_model!} =>
      "config :ash_enterprise, ModelExtractor",
    {AshEnterprise.Test.Execution.FakeBoard, :start!} => "the NANGO_SECRET_KEY OS variable",
    {AshEnterprise.Test.Execution.NoNetwork, :block!} => "the NANGO_SECRET_KEY OS variable",
    {AshEnterprise.Test.Execution.JudgeWire, :put} => "the judge wire's state in app env",
    {AshEnterprise.Test.Execution.JudgeWire, :reset} => "the judge wire's state in app env",
    {AshEnterprise.Test.FootprintGate, :start} =>
      "the suite's footprint collector, from test_helper.exs",
    {AshEnterprise.Test.OutboundWebhooks, :stub_network!} =>
      "config :ash_enterprise, the webhook Transport and Egress",
    {AshEnterprise.Test.Process.FlakyMailer, :install} =>
      "config :ash_enterprise, AshEnterprise.Mailer",
    {AshEnterprise.Test.Quality.SuiteRuns, :designate!} =>
      "config :ash_enterprise, the quality Evaluation",
    {AshEnterprise.Test.RegistryActivation, :point_transport!} =>
      "config :ash_enterprise, the registry Transport",
    {AshEnterprise.Test.RegistryActivation, :lossy_registry!} => "point_transport!/1",
    {AshEnterprise.Test.RegistryActivation, :restore_env} => "config :ash_enterprise, any key"
  }

  defp paths, do: Enum.reject(Path.wildcard("test/**/*_test.exs"), &(&1 == @this_file))

  defp seed do
    @seed
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.reject(&String.starts_with?(&1, "#"))
  end

  test "an async file writes no node-global state" do
    assert ScopedEnv.Guard.global_writes(paths(), allow: @global_write_allow) == []
  end

  test "a helper that writes node-global state is listed with what it writes" do
    unlisted =
      for {module, fun} <- helper_writers(),
          not Map.has_key?(@helper_write_allow, {module, fun}),
          do: "#{inspect(module)}.#{fun}: writes node-global state; scope it or list it"

    stale =
      for {module, fun} <- Map.keys(@helper_write_allow),
          {module, fun} not in helper_writers(),
          do: "#{inspect(module)}.#{fun}: no longer writes node-global state; delete its entry"

    assert unlisted ++ stale == []
  end

  test "an async file calls no helper that writes node-global state" do
    writers = helper_writers()

    offences =
      for path <- paths(),
          ScopedEnv.Guard.async?(File.read!(path)),
          {module, fun} <- HelperWrites.called(path, writers),
          do: "#{path}: calls #{inspect(module)}.#{fun}, which writes node-global state"

    assert offences == []
  end

  test "a serial test file is on the seed list or names the global resource that forces it" do
    unexplained = serial_without_reason()

    offences =
      for path <- paths(),
          path not in seed(),
          path in unexplained,
          not ScopedEnv.Guard.async?(File.read!(path)),
          do:
            "#{path}: not `async: true`. Make it async, or write `async: false` with a comment " <>
              "within 4 lines above it naming the global resource"

    assert offences == []
  end

  test "every seed entry is still a test file" do
    offences =
      for path <- seed(),
          not File.exists?(path),
          do: "#{path}: gone; delete its line from #{@seed}"

    assert offences == []
  end

  # A serial file has a reason when every `async: false` in it is commented. A serial file with no
  # `async: false` line at all (ExUnit's default) has none.
  defp serial_without_reason do
    undocumented =
      paths()
      |> ScopedEnv.Guard.undocumented_serial()
      |> Enum.map(&(&1 |> String.split(":", parts: 2) |> hd()))

    plain = for path <- paths(), not (File.read!(path) =~ "async: false"), do: path
    Enum.uniq(undocumented ++ plain)
  end

  defp helper_writers, do: HelperWrites.writers(Path.wildcard("test/support/**/*.ex"))
end
