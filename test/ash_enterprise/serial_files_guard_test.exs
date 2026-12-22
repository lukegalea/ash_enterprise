defmodule AshEnterprise.SerialFilesGuardTest do
  @moduledoc """
  Keeps the async suite async. The serial phase is nearly all of this suite's wall clock, so:

    * an async file writes no node-global state (`ScopedEnv.Guard.global_writes/2`);
    * a new serial file is refused unless it is on `test/serial_files.txt` or says, in a comment
      within 4 lines above `async: false`, which global resource forces it.

  Plain file reads, no database.
  """

  use ExUnit.Case, async: true

  @this_file "test/ash_enterprise/serial_files_guard_test.exs"
  @seed "test/serial_files.txt"

  # Async files that still write global state today. Each should move to ScopedEnv.Test (or turn
  # serial with a reason) and leave this list.
  @global_write_allow [
    "test/ash_enterprise/canonical/conversation_reads_test.exs",
    "test/ash_enterprise/mdm/llm_proposer_test.exs",
    "test/mix/changed_tests_test.exs"
  ]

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
end
