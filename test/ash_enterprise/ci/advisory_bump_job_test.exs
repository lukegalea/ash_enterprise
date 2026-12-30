defmodule AshEnterprise.CI.AdvisoryBumpJobTest do
  @moduledoc """
  The scheduled advisory bump fetches every project whose lockfile it bumps.

  `mix deps.update ash` knows a package that only a git dependency brings in once that git
  dependency is on disk. In a project that was never fetched it stops with "Unknown dependency
  ash for environment dev", the job fails and no pull request opens. The step that bumps does
  not fetch, so the job does, for each lockfile it names.
  """

  use ExUnit.Case, async: true

  @workflow ".github/workflows/supply-chain.yml"

  setup_all do
    %{steps: YamlElixir.read_from_file!(@workflow)["jobs"]["bump"]["steps"]}
  end

  test "each bumped lockfile's project is fetched before the bump", %{steps: steps} do
    at = Enum.find_index(steps, &(&1["id"] == "bump"))
    others = steps |> Enum.at(at) |> get_in(["with", "lockfiles"]) |> String.split()

    fetched =
      for %{"run" => "mix deps.get"} = step <- Enum.take(steps, at),
          do: step["working-directory"] || "."

    assert Enum.map(["mix.lock" | others], &Path.dirname/1) -- fetched == []
  end

  test "the bump covers every other lockfile in the repository", %{steps: steps} do
    named = Enum.find(steps, &(&1["id"] == "bump"))["with"]["lockfiles"] |> String.split()

    {tracked, 0} = System.cmd("git", ["ls-files", "mix.lock", "*/mix.lock"])

    assert Enum.sort(["mix.lock" | named]) == tracked |> String.split() |> Enum.sort()
  end
end
