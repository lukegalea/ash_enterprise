defmodule AshEnterprise.Journeys.World.MatchCandidate do
  @moduledoc """
  A review-banded match candidate a journey's steps can open by name: the same
  production actions the browser fixture runs, with the staged record's label carrying
  the bound name. The administrator also holds the Data Steward role, because the
  verdict actions are person-gated and the journey's steps run them as the steward.
  """

  @behaviour AshEnterprise.Journeys.World.Record

  require Ash.Query

  alias AshEnterprise.Platform.DemoData
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Platform.StarterRoles
  alias AshEnterprise.Security.Role
  alias AshEnterprise.Security.UserRole

  @impl true
  def prepare!(%{tenant: tenant, admin: admin}) do
    Seeder.ensure_role(tenant, :data_steward, dry_run?: false)

    role =
      Role
      |> Ash.Query.filter(name == ^StarterRoles.fetch!(:data_steward).name)
      |> Ash.read_one!(tenant: tenant, authorize?: false)

    UserRole
    |> Ash.Changeset.for_create(:assign, %{user_id: admin.id, role_id: role.id},
      tenant: tenant,
      authorize?: false
    )
    |> Ash.create!(tenant: tenant, authorize?: false)
  end

  @impl true
  def seed!(name, %{tenant: tenant, admin: admin}) do
    tenant
    |> DemoData.review_candidates(admin, 1, prefix: name)
    |> List.first()
  end
end
