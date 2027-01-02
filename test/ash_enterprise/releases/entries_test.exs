defmodule AshEnterprise.Releases.EntriesTest do
  @moduledoc """
  What a release's request for an agent resolves to: none published and one that cannot be
  read are two answers, and the second says nothing of what is stored.
  """

  # Not async: `AssistantFixtures.in_zone!/1` rewrites application environment.
  use AshEnterprise.DataCase, async: false

  import Ecto.Query, only: [from: 2]

  alias AshEnterprise.Assistant.Agent
  alias AshEnterprise.Execution.Release.Entries
  alias AshEnterprise.Test.AssistantFixtures, as: F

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
end
