defmodule AshEnterprise.Mix.TaskOptionsTest do
  @moduledoc """
  Every mix task in `lib/mix/tasks` refuses what it cannot read, and an option given twice,
  before it does anything. No test here checks a connection out, so a task that went on to the
  database would fail with an ownership error, not with the refusal asserted.

  A new task reads its options with `AshEnterprise.Mix.Helpers.parse_opts!/3` or
  `parse_args!/4` and gets a row in `@tasks`; without the row the first test fails.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Mix.Helpers
  alias Mix.Tasks.AshEnterprise.Flags, as: Task

  # Task => an option of it that takes a value, one that does not, and the words it takes.
  @tasks %{
    "ash_enterprise.api.contract" => [value: "--base", flag: "--check"],
    "ash_enterprise.assistant.enable" => [value: "--posture"],
    "ash_enterprise.assistant.eval" => [value: "--only"],
    "ash_enterprise.audit.export" => [value: "--tenant"],
    "ash_enterprise.audit.verify" => [value: "--tenant"],
    "ash_enterprise.backup.drill" => [value: "--dump", flag: "--keep"],
    "ash_enterprise.bpmn.event_starts" => [flag: "--apply"],
    "ash_enterprise.bpmn.publish" => [],
    "ash_enterprise.bpmn.redrive" => [value: "--tenant"],
    "ash_enterprise.bpmn.setup" => [],
    "ash_enterprise.certification.ingest" => [value: "--line", words: ["DIR"]],
    "ash_enterprise.certify.checks" => [value: "--commit"],
    "ash_enterprise.certify.compile" => [value: "--tenant"],
    "ash_enterprise.compliance.seed" => [value: "--org"],
    "ash_enterprise.data_inventory" => [flag: "--check"],
    "ash_enterprise.demo" => [value: "--password-file", flag: "--history"],
    "ash_enterprise.erasure.erase_person" => [value: "--email", flag: "--apply"],
    "ash_enterprise.erasure.scopes" => [],
    "ash_enterprise.erasure.seal_people" => [value: "--tenant", flag: "--apply"],
    "ash_enterprise.erasure.shred" => [
      value: "--reason",
      flag: "--yes",
      words: ["connection:some-ref"]
    ],
    "ash_enterprise.explore.labels" => [flag: "--check"],
    "ash_enterprise.flags" => [value: "--org", words: ["on", "some.flag"]],
    "ash_enterprise.forecast_backtest" => [value: "--tenant", flag: "--json"],
    "ash_enterprise.greenmask.drill" => [value: "--config", flag: "--keep"],
    "ash_enterprise.integration.accounts" => [value: "--email"],
    "ash_enterprise.integration.link" => [value: "--label"],
    "ash_enterprise.integration.project" => [value: "--linked-account"],
    "ash_enterprise.integration.sync" => [value: "--linked-account", flag: "--unblock"],
    "ash_enterprise.integration.tag" => [value: "--residency", flag: "--clear"],
    "ash_enterprise.journeys.operated.prepare" => [value: "--credentials"],
    "ash_enterprise.legacy.project" => [],
    "ash_enterprise.legacy.setup" => [flag: "--schema-only"],
    "ash_enterprise.mdm.people" => [value: "--organization"],
    "ash_enterprise.migrations.rollback" => [value: "--repo"],
    "ash_enterprise.migrations.sql" => [value: "--repo"],
    "ash_enterprise.package_refs" => [flag: "--check"],
    "ash_enterprise.packs.install" => [value: "--tenant", flag: "--list", words: ["some_pack"]],
    "ash_enterprise.platform.grant_operator" => [value: "--email"],
    "ash_enterprise.platform.grant_role" => [value: "--tenant", flag: "--apply"],
    "ash_enterprise.residency" => [flag: "--check"],
    "ash_enterprise.roadmap" => [flag: "--check"],
    "ash_enterprise.seed" => [value: "--email", flag: "--privileges-only"],
    "ash_enterprise.site_routes" => [flag: "--check"],
    "ash_enterprise.standards.review" => [value: "--base", words: ["."]],
    "ash_enterprise.standards.standing" => [value: "--tenant", flag: "--dry-run", words: ["."]],
    "ash_enterprise.system_one.replay_facts" => [value: "--file", flag: "--dry-run"],
    "ash_enterprise.system_one.seal_judged_state" => [value: "--tenant", flag: "--apply"],
    "ast.check" => [value: "--format", flag: "--semantic"],
    "cdm.gen.resource" => [value: "--domain", flag: "--dry-run", words: ["Currency"]],
    "l10n.generate" => [value: "--locale", flag: "--dry-run"],
    "l10n.review_queue" => [value: "--accept", flag: "--count"]
  }

  test "every task of this application has a row above" do
    {:ok, modules} = :application.get_key(:ash_enterprise, :modules)

    tasks =
      for module <- modules, match?(["Mix", "Tasks" | _], Module.split(module)) do
        Mix.Task.task_name(module)
      end

    assert Enum.sort(tasks) == @tasks |> Map.keys() |> Enum.sort()
  end

  test "no task parses its options another way" do
    other =
      for path <- Path.wildcard("lib/mix/**/*.ex"),
          path != "lib/mix/helpers.ex",
          path |> File.read!() |> Code.string_to_quoted!() |> names_option_parser?(),
          do: path

    assert other == [], "read options with AshEnterprise.Mix.Helpers: #{inspect(other)}"
  end

  # Mix runs a task's requirements before the task: with "app.start" there, the application
  # would be running before the options are read.
  test "no task requires the application started" do
    for {task, _row} <- @tasks do
      refute "app.start" in Mix.Task.requirements(Mix.Task.get!(task)), task
    end
  end

  for {task, row} <- @tasks do
    test "#{task} refuses what it cannot read" do
      for {argv, named} <- unreadable(unquote(row)) do
        error =
          assert_raise Mix.Error, fn -> Mix.Task.get!(unquote(task)).run(argv) end

        assert error.message =~ "nothing was done: cannot read", "#{inspect(argv)}"
        assert error.message =~ named, "#{inspect(argv)}: #{error.message}"
        assert error.message =~ "`mix help #{unquote(task)}`"
      end
    end
  end

  test "an option declared to repeat may, and every value is kept" do
    switches = [team: :keep, percentage: :integer]

    assert Helpers.parse_opts!(Task, ~w(--team a --team b --percentage 5), switches) ==
             [team: "a", team: "b", percentage: 5]

    assert_raise Mix.Error, ~r/cannot read --percentage given twice/, fn ->
      Helpers.parse_opts!(Task, ~w(--team a --percentage 5 --percentage 6), switches)
    end
  end

  test "the words a task takes are returned, and one more is refused" do
    assert Helpers.parse_args!(Task, ~w(on key --org acme), [org: :string], 2) ==
             {[org: "acme"], ["on", "key"]}

    assert_raise Mix.Error, ~r/cannot read extra /, fn ->
      Helpers.parse_args!(Task, ~w(on key extra --org acme), [org: :string], 2)
    end
  end

  test "flags refuses a target given with anything but target" do
    for command <- [["on", "some.flag"], ["off", "some.flag"], ["list"]] do
      assert_raise Mix.Error, ~r/nothing was done: --team/, fn ->
        Task.run(command ++ ~w(--org o --as a@example.test --team t))
      end
    end
  end

  test "packs.install --list takes no name and no other option" do
    for argv <- [
          ~w(some_pack --list),
          ~w(--list --tenant t),
          ~w(some_pack --list --tenant t --as a)
        ] do
      assert_raise Mix.Error, ~r/^nothing was done: --list takes no pack name/, fn ->
        Mix.Tasks.AshEnterprise.Packs.Install.run(argv)
      end
    end
  end

  # Each argument list with what the refusal must name.
  defp unreadable(row) do
    words = row[:words] || []

    [
      {words ++ ["--no-such-option"], "--no-such-option"},
      {words ++ ["one-word-too-many"], "one-word-too-many"}
    ] ++ unreadable_value(words, row[:value]) ++ unreadable_flag(words, row[:flag])
  end

  defp unreadable_value(_words, nil), do: []

  defp unreadable_value(words, option) do
    [
      {words ++ [option <> "x", "a"], option <> "x"},
      {words ++ [option], option},
      {words ++ [option, ""], option},
      {words ++ [option, "a", option, "b"], option <> " given twice"}
    ]
  end

  defp unreadable_flag(_words, nil), do: []

  defp unreadable_flag(words, option) do
    [
      {words ++ [option <> "x"], option <> "x"},
      {words ++ [option <> "=perhaps"], option},
      {words ++ [option, option], option <> " given twice"}
    ]
  end

  defp names_option_parser?(ast) do
    {_ast, found?} =
      Macro.prewalk(ast, false, fn
        {:__aliases__, _, [:OptionParser | _]} = node, _found? -> {node, true}
        node, found? -> {node, found?}
      end)

    found?
  end
end
