defmodule AshEnterprise.Journeys.LegacyWorldTest do
  @moduledoc """
  A journey's world that binds a person of the old system is seeded in the legacy
  estate's organization, the only one whose administrator the view shows them to.
  """

  use AshEnterprise.DataCase, async: true, group: :legacy_estate

  alias AshEnterprise.Journeys.World
  alias AshEnterprise.Legacy.Estate

  test "binds the old system's row, in the legacy estate, beside its administrator" do
    world =
      struct!(AshJourneys.Dsl.World,
        packs: [],
        bind: [admin: {:tenant_admin, "admin"}, li: {:legacy_person, "lfeng"}],
        timestamps: []
      )

    assert {:ok, %{admin: admin, li: li}} = World.seed(world, [])
    assert admin.organization_id == Estate.organization_id()
    assert li.organization_id == Estate.organization_id()
    assert {li.legacy_id, li.legacy_state, li.lifecycle_status} == {9, "suspended", :inactive}
  end
end
