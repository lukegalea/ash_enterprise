defmodule AshEnterprise.Journeys.World.LegacyPerson do
  @moduledoc """
  A person of the old system, bound by their login.

  Nothing is made here. The old system's rows are written by the old system, and here by
  its stand-in, `priv/legacy/seed.sql`, which `mix ash_enterprise.legacy.setup` applies
  before the browser tier runs. The record is what `AshEnterprise.Legacy.User` reads of
  one of them through the view.

  Every one of those rows belongs to the legacy estate's organization, so a world that
  binds one is seeded in that organization (`seed_organization/2`), as
  `mix ash_enterprise.seed` seeds it.
  """

  @behaviour AshEnterprise.Journeys.World.Record

  require Ash.Query

  alias AshEnterprise.Legacy.User
  alias AshEnterprise.Platform.Seeder

  @impl true
  def seed_organization(email, password) do
    case Seeder.seed_legacy_estate(email: email, password: password) do
      :already_seeded -> raise "the legacy estate is already seeded; a journey's world seeds it"
      seeded -> seeded
    end
  end

  @impl true
  def prepare!(_context), do: :ok

  @impl true
  def seed!(login, %{tenant: tenant}) do
    User
    |> Ash.Query.filter(login == ^login)
    |> Ash.read_one!(tenant: tenant, authorize?: false, not_found_error?: true)
  end
end
