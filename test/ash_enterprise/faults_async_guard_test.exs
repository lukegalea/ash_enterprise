defmodule AshEnterprise.FaultsAsyncGuardTest do
  @moduledoc """
  An async test file arms no fault point. Armed points live in the node-global application
  environment (`AshEnterprise.Faults`), so a fault one async file arms fires in whichever
  concurrent test reaches the point first, and its `Faults.disarm_all/0` disarms everyone's.

  The serial-file guard (`ScopedEnv.Guard.global_writes/2`) reads only test-file lines, and the
  environment write behind `Faults.arm/3` is in `lib/`, so it cannot see this. This reads
  each async file for `Faults.arm`/`Faults.disarm` and for the `lib/` functions that arm a
  point on its behalf (the showcase's fault controls).

  Plain file reads, no database.
  """

  use ExUnit.Case, async: true

  @this_file "test/ash_enterprise/faults_async_guard_test.exs"

  # Async files allowed to arm a fault point. Empty: a file that arms one is serial.
  @allow []

  test "an async file arms no fault point" do
    arming = ~r/\bFaults\.(arm|disarm)|\b(#{Enum.join(arming_functions(), "|")})\b/

    offences =
      for path <- Path.wildcard("test/**/*_test.exs"),
          path != @this_file,
          path not in @allow,
          source = File.read!(path),
          ScopedEnv.Guard.async?(source),
          source =~ arming,
          do:
            "#{path}: arms a node-global fault point in an async file. Make it `async: false` " <>
              "with a comment naming AshEnterprise.Faults"

    assert offences == []
  end

  test "the showcase's fault controls are among the arming functions" do
    for name <- ~w(arm_lost_answer arm_model_timeout kill_after_registry_accepts
                   lose_registry_answer time_out_model_after_lookups),
        do: assert(name in arming_functions(), name)
  end

  # The public functions in lib/ that arm a fault point: those that call Faults.arm, and those
  # that call one of them in the same file. Faults itself is left out (`Faults.arm` is matched
  # by name above).
  defp arming_functions do
    for path <- Path.wildcard("lib/**/*.ex"),
        path != "lib/ash_enterprise/faults.ex",
        source = path |> File.read!() |> code(),
        source =~ "Faults.arm",
        name <- arming_in(functions(source)),
        uniq: true,
        do: name
  end

  # The source without docs, specs and comments, which name functions they do not call.
  defp code(source),
    do:
      String.replace(source, ~r/@(doc|moduledoc|spec|typedoc)\s+(""".*?"""|[^\n]*)|#[^\n]*/s, "")

  # {name, public?, body} for each def/defp clause, by its text.
  defp functions(source) do
    for [_, kind, name, body] <-
          Regex.scan(~r/^\s+(defp?) ([a-z_]\w*[?!]?)(.*?)(?=^\s+defp? |\z)/ms, source),
        do: {name, kind == "def", body}
  end

  defp arming_in(functions, found \\ MapSet.new()) do
    calls = fn body -> body =~ "Faults.arm" or Enum.any?(found, &(body =~ ~r/\b#{&1}\b/)) end
    next = for {name, _, body} <- functions, calls.(body), into: found, do: name

    if MapSet.equal?(next, found),
      do: for({name, true, _} <- functions, name in found, uniq: true, do: name),
      else: arming_in(functions, next)
  end
end
