defmodule Battery.Integration.PlatformPrivilegedRolesSeamTest do
  @moduledoc """
  Scenario — the platform base's grant machinery (`ash_platform`) over a real host's
  grant rows in Postgres: the battery's privilege catalogue
  (`Battery.Platform.Privilege`, an `AshPlatform.Security.PrivilegeCatalogue`), its roles,
  and the role rows and team memberships its actor context reads, through
  `Battery.Platform.PrivilegedRoles` (`use AshPlatform.Security.PrivilegedRoles`).

  Asserted: a role is privileged by what it grants, never by its name, read through the
  attribute-tenanted role privileges; who holds a role is a direct assignment or a team
  membership while the assignment is in force, in the tenant asked about only; a deleted
  role or team grants nothing until it is restored; a grant
  that makes a held role privileged is stamped `privileged` with the role's name, and one
  that does not is stamped `false`; an operator-only privilege is refused to a person,
  naming the host's path, and granted by a system actor.
  """

  use ExUnit.Case, async: false

  alias Battery.Platform.{
    Privilege,
    PrivilegedRoles,
    Role,
    RolePrivilege,
    SystemActor,
    Team,
    TeamMembership,
    TeamRole,
    UserRole
  }

  @tables ~w(battery_platform_user_roles battery_platform_team_roles
             battery_platform_team_memberships battery_platform_role_privileges
             battery_platform_privileges battery_platform_roles battery_platform_teams)

  defmodule Person do
    @moduledoc false
    defstruct [:id, :owning_business_unit_id, :__metadata__]
  end

  setup do
    Ecto.Adapters.SQL.Sandbox.checkout(Battery.Repo, sandbox: false)
    for table <- @tables, do: Battery.Repo.query!("DELETE FROM " <> table)

    org = Ash.UUID.generate()
    %{org: org, other_org: Ash.UUID.generate(), opts: [authorize?: false, tenant: org]}
  end

  defp privilege!(resource_name, verb) do
    Ash.create!(
      Privilege,
      %{resource_name: resource_name, access_right: verb, name: "prv-#{verb}-#{resource_name}"},
      authorize?: false
    )
  end

  defp role!(org, name \\ "A role"),
    do: Ash.create!(Role, %{name: name}, tenant: org, authorize?: false)

  defp grant_row!(org, role, privilege) do
    Ash.create!(
      RolePrivilege,
      %{role_id: role.id, privilege_id: privilege.id, depth: :global},
      tenant: org,
      authorize?: false
    )
  end

  defp grant(org, role, privilege, opts) do
    RolePrivilege
    |> Ash.Changeset.for_create(
      :grant,
      %{role_id: role.id, privilege_id: privilege.id, depth: :global},
      Keyword.merge([tenant: org], opts)
    )
    |> Ash.create()
  end

  defp assign!(org, user_id, role, attrs \\ %{}) do
    Ash.create!(UserRole, Map.merge(%{user_id: user_id, role_id: role.id}, attrs),
      tenant: org,
      authorize?: false
    )
  end

  @role inspect(Role)
  @operator "Battery.Platform.OperatorLedger"
  @order "Battery.Platform.WorkOrder"

  describe "privileged roles in Postgres" do
    test "by what the role grants, never by its name", ctx do
      named = role!(ctx.org, "Administrator")
      grant_row!(ctx.org, named, privilege!(@order, :write))

      plain = role!(ctx.org, "Helper")
      grant_row!(ctx.org, plain, privilege!(@role, :assign))

      operator = role!(ctx.org, "Ops")
      grant_row!(ctx.org, operator, privilege!(@operator, :read))

      assert PrivilegedRoles.privileged_role_ids([named.id, plain.id, operator.id], ctx.opts) ==
               MapSet.new([plain.id, operator.id])

      refute PrivilegedRoles.privileged?(named.id, ctx.opts)
    end

    test "another tenant's grants make no role privileged here", ctx do
      role = role!(ctx.org)
      grant_row!(ctx.other_org, role, privilege!(@role, :write))

      refute PrivilegedRoles.privileged?(role.id, ctx.opts)
    end
  end

  describe "who holds a role" do
    setup ctx do
      role = role!(ctx.org)
      team = Ash.create!(Team, %{name: "A team"}, ctx.opts)
      member = Ash.UUID.generate()
      Ash.create!(TeamRole, %{team_id: team.id, role_id: role.id}, ctx.opts)
      Ash.create!(TeamMembership, %{team_id: team.id, user_id: member}, ctx.opts)

      %{role: role, team: team, member: member}
    end

    test "directly or through a team, while in force, in the tenant asked about", ctx do
      [direct, expired, elsewhere] = for _ <- 1..3, do: Ash.UUID.generate()

      assign!(ctx.org, direct, ctx.role)
      assign!(ctx.org, expired, ctx.role, %{valid_until: DateTime.add(DateTime.utc_now(), -60)})
      assign!(ctx.other_org, elsewhere, ctx.role)

      assert Enum.sort(PrivilegedRoles.holder_ids(ctx.role.id, ctx.opts)) ==
               Enum.sort([direct, ctx.member])
    end

    test "a deleted role or team grants nothing, and grants again once restored", ctx do
      grant_row!(ctx.org, ctx.role, privilege!(@role, :write))
      assert granted?(ctx)

      for record <- [ctx.role, ctx.team] do
        deleted = Ash.update!(record, %{archived_at: DateTime.utc_now()}, ctx.opts)
        refute granted?(ctx)

        Ash.update!(deleted, %{archived_at: nil}, ctx.opts)
        assert granted?(ctx)
      end

      Ash.update!(ctx.team, %{archived_at: DateTime.utc_now()}, ctx.opts)
      assert PrivilegedRoles.holder_ids(ctx.role.id, ctx.opts) == []
    end
  end

  # Whether the member's actor context grants what the team's role does.
  defp granted?(ctx) do
    context =
      Battery.Platform.ActorContext.build(%Person{id: ctx.member}, tenant: ctx.org)

    context.grants != %{}
  end

  describe "a grant's audit stamp" do
    test "privileged, with the role's name, when it makes a held role privileged", ctx do
      role = role!(ctx.org, "Directory Steward")
      assign!(ctx.org, Ash.UUID.generate(), role)

      assert {:ok, row} = grant(ctx.org, role, privilege!(@role, :write), authorize?: false)

      assert row.__metadata__.audit_metadata ==
               %{"privileged" => true, "role_name" => "Directory Steward"}
    end

    test "false when nobody holds the role, or the privilege is not privileged", ctx do
      unheld = role!(ctx.org)
      assert {:ok, row} = grant(ctx.org, unheld, privilege!(@role, :write), authorize?: false)
      assert row.__metadata__.audit_metadata == %{"privileged" => false}

      held = role!(ctx.org)
      assign!(ctx.org, Ash.UUID.generate(), held)
      assert {:ok, row} = grant(ctx.org, held, privilege!(@order, :read), authorize?: false)
      assert row.__metadata__.audit_metadata == %{"privileged" => false}
    end
  end

  describe "an operator-only privilege" do
    test "is refused to a person, naming the host's path", ctx do
      person = %Person{id: Ash.UUID.generate()}

      assert {:error, %Ash.Error.Invalid{errors: [error]}} =
               grant(ctx.org, role!(ctx.org), privilege!(@operator, :read), actor: person)

      assert error.field == :privilege_id
      assert error.message =~ "reserved for the platform operator"
      assert error.message =~ "the operator task"
    end

    test "is granted by a system actor", ctx do
      assert {:ok, _} =
               grant(ctx.org, role!(ctx.org), privilege!(@operator, :read),
                 actor: SystemActor.seed()
               )
    end
  end
end
