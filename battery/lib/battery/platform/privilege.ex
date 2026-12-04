defmodule Battery.Platform.Privilege do
  @moduledoc false
  # A verb on a resource: the catalogue a role privilege points at. Not tenant data.
  use Ash.Resource,
    domain: Battery.Domain,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "battery_platform_privileges"
    repo Battery.Repo
  end

  actions do
    defaults [:read, create: [:resource_name, :access_right]]
  end

  attributes do
    uuid_primary_key :id
    attribute :resource_name, :string, allow_nil?: false, public?: true

    attribute :access_right, AshPlatform.Security.Types.AccessRightType,
      allow_nil?: false,
      public?: true
  end
end
