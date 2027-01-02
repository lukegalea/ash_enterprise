defmodule Battery.Platform.Team do
  @moduledoc false
  # A team: what a membership belongs to. The actor context reads whether it is deleted.
  use Ash.Resource,
    domain: Battery.Domain,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "battery_platform_teams"
    repo Battery.Repo
  end

  actions do
    defaults [:read, create: [:name], update: [:archived_at]]
  end

  multitenancy do
    strategy :attribute
    attribute :organization_id
    global? true
  end

  attributes do
    uuid_primary_key :id, writable?: true
    attribute :organization_id, :uuid, public?: true
    attribute :name, :string, allow_nil?: false, public?: true
    # Set when the team is deleted: its memberships and roles stay, and grant nothing.
    attribute :archived_at, :utc_datetime_usec, public?: true
  end
end
