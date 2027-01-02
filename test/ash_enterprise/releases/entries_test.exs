defmodule AshEnterprise.Releases.EntriesTest do
  @moduledoc """
  What a release's request for an agent or a suite resolves to: none published and one that cannot be
  read are two answers, and the second says nothing of what is stored.
  """

  # Not async: `AssistantFixtures.in_zone!/1` rewrites application environment.
  use AshEnterprise.DataCase, async: false

  import Ecto.Query, only: [from: 2]

  alias AshEnterprise.Assistant.Agent
  alias AshEnterprise.Execution.Release.Entries
  alias AshEnterprise.Test.AssistantFixtures, as: F
  alias AshEnterprise.Test.Quality.Comparisons

  setup do
    F.in_zone!()
    :ok
  end

  test "an agent nobody published has no published version" do
    assert {:error, message} = Entries.resolve(:agent, Agent.key(), F.tenant!().tenant)
    assert message =~ "has no published version"
  end

  test "a published version that cannot be read is not said to be missing" do
    ctx = F.tenant!()
    version = F.published!(ctx)
    assert {:ok, %{}} = Entries.resolve(:agent, Agent.key(), ctx.tenant)

    from(v in "exec_agent_versions",
      where: v.id == type(^version.id, Ecto.UUID),
      update: [set: [authority: ^%{"type" => "SYNTHETIC-CONTENT"}]]
    )
    |> AshEnterprise.Repo.update_all([])

    assert {:error, message} = Entries.resolve(:agent, Agent.key(), ctx.tenant)
    assert message =~ "could not be read"
    refute message =~ "SYNTHETIC-CONTENT"
  end

  test "a suite is told apart the same way" do
    ctx = F.tenant!()
    key = "clinic.entries.#{System.unique_integer([:positive])}"
    assert {:error, message} = Entries.resolve(:suite, key, ctx.tenant)
    assert message =~ "has no published version"

    suite = Comparisons.suite!(ctx, [Comparisons.plain("one")], key)
    assert {:ok, %{}} = Entries.resolve(:suite, key, ctx.tenant)

    from(s in "quality_suites",
      where: s.id == type(^suite.id, Ecto.UUID),
      update: [set: [thresholds: fragment("'\"SYNTHETIC-CONTENT\"'::jsonb")]]
    )
    |> AshEnterprise.Repo.update_all([])

    assert {:error, message} = Entries.resolve(:suite, key, ctx.tenant)
    assert message =~ "could not be read"
    refute message =~ "SYNTHETIC-CONTENT"
  end
end
