defmodule Battery.Platform.RolePrivilege do
  @moduledoc false
  # A grant-source row the actor context reads with authorization off.
  use Ash.Resource,
    domain: Battery.Domain,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "battery_platform_role_privileges"
    repo Battery.Repo
  end

  actions do
    defaults [:read, create: [:role_id, :depth, :privilege_id]]
  end

  multitenancy do
    strategy :attribute
    attribute :organization_id
    global? true
  end

  attributes do
    uuid_primary_key :id, writable?: true
    attribute :organization_id, :uuid, public?: true
    attribute :role_id, :uuid, allow_nil?: false, public?: true
    attribute :depth, AshPlatform.Security.Types.PrivilegeDepth, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :privilege, Battery.Platform.Privilege, allow_nil?: false, public?: true
  end
end
