defmodule AshEnterprise.CI.PushGateShardsTest do
  @moduledoc """
  The push gate checks the shard plan CI runs. `scripts/pre-ci` runs
  `ci-shard.exs check N` before a push, and CI splits the suite by its matrix length
  (`strategy.job-total`). When the two differ, the gate proves a plan CI never uses.
  """

  use ExUnit.Case, async: true

  @workflow ".github/workflows/ci.yml"
  @script "scripts/pre-ci"

  test "pre-ci checks the shard counts of ci.yml's matrices" do
    jobs = YamlElixir.read_from_file!(@workflow)["jobs"]
    pre_ci = File.read!(@script)

    for {job, args} <- [{"test-shards", "check"}, {"durability-shards", "durability check"}] do
      assert counts(pre_ci, args) == [matrix_length(jobs, job)],
             "#{@script}'s `ci-shard.exs #{args} N` must name #{job}'s matrix length in #{@workflow}"
    end
  end

  defp matrix_length(jobs, job), do: length(jobs[job]["strategy"]["matrix"]["partition"])

  defp counts(pre_ci, args) do
    line = ~r/^step [\w-]+ elixir scripts\/ci-shard\.exs #{args} (\d+)\s*$/m
    for [_, n] <- Regex.scan(line, pre_ci), do: String.to_integer(n)
  end
end
