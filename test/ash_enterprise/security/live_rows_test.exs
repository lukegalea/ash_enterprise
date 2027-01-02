defmodule AshEnterprise.Security.LiveRowsTest do
  @moduledoc """
  The actor context reads live roles, teams and assignments only: what a person may do after
  a role, a team, a business unit, a membership or an assignment is deleted, and after a role
  is restored. Every write is the real action, by the organization's administrator.

  `AshEnterprise.Security.RoleAssigners` asks its own query who can assign roles. It has to
  give the answer the actor context gives, so each case compares the two. SYNTHETIC.
  """

  use AshEnterprise.DataCase, async: true

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3, actor: 1]

  alias AshEnterprise.Accounts.{BusinessUnit, Team, TeamMembership}
  alias AshEnterprise.Platform.{AutomationPrincipal, SystemActor}

  alias AshEnterprise.Security.{
    ActorContext,
    AutomationRole,
    Role,
    RoleAssigners,
    RolePrivilege,
    TeamRole,
    UserRole
  }

  @assigns {UserRole, :create, :global}
  @reads_teams {Team, :read, :global}

  setup do
    admin = tenant!()

    %{
      admin: admin,
      tenant: admin.tenant,
      unit: admin.user.owning_business_unit_id,
      opts: [actor: admin.actor, tenant: admin.tenant],
      system: [actor: SystemActor.seed(), tenant: admin.tenant]
    }
  end

  defp one!(resource, filter, ctx) do
    resource
    |> Ash.Query.filter_input(filter)
    |> Ash.read_one!(authorize?: false, tenant: ctx.tenant)
  end

  defp role!(name, ctx), do: one!(Role, [name: name], ctx)

  # A role of its own, held by nobody: `member!/3` makes the role with its holder.
  defp role_without_holders!(name, grants, ctx) do
    maker = member!(ctx.admin, name, grants)
    Ash.destroy!(one!(UserRole, [user_id: maker.user.id], ctx), ctx.opts)
    role!(name, ctx)
  end

  defp team_with!(role, member, ctx) do
    team =
      Ash.create!(
        Team,
        %{
          name: "Crew #{System.unique_integer([:positive])}",
          team_type: :owner,
          owning_business_unit_id: ctx.unit
        },
        ctx.opts
      )

    membership = TeamMembership.create!(%{team_id: team.id, user_id: member.user.id}, ctx.opts)
    team_role = TeamRole.assign!(%{team_id: team.id, role_id: role.id}, ctx.opts)
    %{team: team, membership: membership, team_role: team_role}
  end

  # As on a new request: the context is built again.
  defp reads_teams?(member, ctx) do
    case Ash.read(Team, actor: actor(member.user), tenant: ctx.tenant) do
      {:ok, teams} -> teams != []
      {:error, %Ash.Error.Forbidden{}} -> false
    end
  end

  defp assigns_roles?(member, ctx),
    do: Ash.can?({UserRole, :assign}, actor(member.user), tenant: ctx.tenant)

  # With the administrator's own assignment gone, `member` is the only one who could.
  defp alone!(ctx),
    do: Ash.destroy!(one!(UserRole, [user_id: ctx.admin.user.id], ctx), ctx.system)

  defp assert_both_say(expected, member, ctx) do
    assert assigns_roles?(member, ctx) == expected
    assert RoleAssigners.standing(ctx.tenant) == if(expected, do: :open_ended, else: :nobody)
  end

  describe "a deleted role" do
    test "grants nothing, and grants again once restored", ctx do
      holder = member!(ctx.admin, "Reads teams", [@reads_teams])
      on_team = member!(ctx.admin, "Nothing", [])
      role = role!("Reads teams", ctx)
      team_with!(role, on_team, ctx)

      assert reads_teams?(holder, ctx)
      assert reads_teams?(on_team, ctx)

      Ash.destroy!(role, ctx.opts)
      refute reads_teams?(holder, ctx)
      refute reads_teams?(on_team, ctx)

      role.id |> Role.get_archived!(ctx.opts) |> Role.restore!(ctx.opts)
      assert reads_teams?(holder, ctx)
      assert reads_teams?(on_team, ctx)
    end

    test "leaves the person's other roles alone", ctx do
      holder = member!(ctx.admin, "Reads teams", [@reads_teams])
      other = role_without_holders!("Also reads teams", [@reads_teams], ctx)
      UserRole.assign!(%{user_id: holder.user.id, role_id: other.id}, ctx.opts)

      Ash.destroy!(other, ctx.opts)
      assert reads_teams?(holder, ctx)
    end

    test "comes back to those whose assignment is in force, and to nobody else", ctx do
      kept = member!(ctx.admin, "Reads teams", [@reads_teams])
      role = role!("Reads teams", ctx)
      [removed, ended] = for name <- ["One", "Two"], do: member!(ctx.admin, name, [])

      for member <- [removed, ended],
          do: UserRole.assign!(%{user_id: member.user.id, role_id: role.id}, ctx.opts)

      Ash.destroy!(role, ctx.opts)

      held = &one!(UserRole, [user_id: &1.user.id, role_id: role.id], ctx)
      Ash.destroy!(held.(removed), ctx.opts)
      past = DateTime.add(DateTime.utc_now(), -1, :day)
      Ash.update!(held.(ended), %{valid_until: past}, [action: :set_valid_until] ++ ctx.opts)

      role.id |> Role.get_archived!(ctx.opts) |> Role.restore!(ctx.opts)
      assert Enum.map([kept, removed, ended], &reads_teams?(&1, ctx)) == [true, false, false]
    end

    test "grants an automation principal nothing", ctx do
      role = role_without_holders!("Reads teams", [@reads_teams], ctx)
      [principal | _] = AutomationPrincipal.names()

      AutomationRole.assign!(
        %{principal: principal, role_id: role.id, scoping_business_unit_id: ctx.unit},
        ctx.opts
      )

      reads? = fn ->
        principal
        |> ActorContext.build_automation(ctx.tenant)
        |> ActorContext.grant(Team, :read)
        |> Map.fetch!(:global?)
      end

      assert reads?.()
      Ash.destroy!(role, ctx.opts)
      refute reads?.()
    end
  end

  describe "a deleted team, membership or assignment" do
    test "takes the team's role from its member, each on its own", ctx do
      role = role_without_holders!("Reads teams", [@reads_teams], ctx)

      for part <- [:team, :membership, :team_role] do
        member = member!(ctx.admin, "Nothing #{part}", [])
        crew = team_with!(role, member, ctx)
        assert reads_teams?(member, ctx)

        Ash.destroy!(Map.fetch!(crew, part), ctx.opts)
        refute reads_teams?(member, ctx)
      end
    end

    test "takes a person's own role", ctx do
      holder = member!(ctx.admin, "Reads teams", [@reads_teams])
      Ash.destroy!(one!(UserRole, [user_id: holder.user.id], ctx), ctx.opts)
      refute reads_teams?(holder, ctx)
    end

    test "takes the one privilege that is deleted", ctx do
      holder = member!(ctx.admin, "Reads", [@reads_teams, {Role, :read, :global}])
      role = role!("Reads", ctx)
      reads_teams = [role_id: role.id, privilege: [resource_name: inspect(Team)]]

      Ash.destroy!(one!(RolePrivilege, reads_teams, ctx), ctx.opts)
      refute reads_teams?(holder, ctx)
      assert ActorContext.grant(ActorContext.for_actor(actor(holder.user)), Role, :read).global?
    end
  end

  describe "a deleted business unit" do
    test "is reached by no grant scoped to it; a grant that names no unit stays", ctx do
      unit =
        Ash.create!(
          BusinessUnit,
          %{name: "Branch", parent_business_unit_id: ctx.unit},
          ctx.opts
        )

      member = member!(ctx.admin, "Nothing", [])

      grants = [{Team, :read, :local}, {Role, :read, :deep}, {UserRole, :read, :global}]
      role = role_without_holders!("Scoped", grants, ctx)

      UserRole.assign!(
        %{user_id: member.user.id, role_id: role.id, scoping_business_unit_id: unit.id},
        ctx.opts
      )

      reach = fn ->
        context = ActorContext.for_actor(actor(member.user))

        for resource <- [Team, Role, UserRole] do
          grant = ActorContext.grant(context, resource, :read)
          {MapSet.to_list(grant.business_unit_ids), grant.global?}
        end
      end

      assert reach.() == [{[unit.id], false}, {[unit.id], false}, {[], true}]
      Ash.destroy!(unit, ctx.opts)
      assert reach.() == [{[], false}, {[], false}, {[], true}]
    end
  end

  describe "who can assign roles, by the actor context and by RoleAssigners" do
    test "a role that is deleted and restored", ctx do
      member = member!(ctx.admin, "Assigner", [@assigns])
      role = role!("Assigner", ctx)
      alone!(ctx)

      assert_both_say(true, member, ctx)
      Ash.destroy!(role, ctx.system)
      assert_both_say(false, member, ctx)
      # Only a person restores. This administrator's context was built while they were one.
      role.id |> Role.get_archived!(ctx.opts) |> Role.restore!(ctx.opts)
      assert_both_say(true, member, ctx)
    end

    test "a team, its membership and its role", ctx do
      role = role_without_holders!("Assigner", [@assigns], ctx)
      member = member!(ctx.admin, "Nothing", [])

      crews =
        for part <- [:team, :membership, :team_role], do: {part, team_with!(role, member, ctx)}

      alone!(ctx)

      # Any one of the three teams is enough.
      for {part, crew} <- crews do
        assert_both_say(true, member, ctx)
        Ash.destroy!(Map.fetch!(crew, part), ctx.system)
      end

      assert_both_say(false, member, ctx)
    end

    test "the privilege on the role", ctx do
      member = member!(ctx.admin, "Assigner", [@assigns])
      role = role!("Assigner", ctx)
      alone!(ctx)

      Ash.destroy!(one!(RolePrivilege, [role_id: role.id], ctx), ctx.system)
      assert_both_say(false, member, ctx)
    end

    test "the business unit the person is in", ctx do
      member = member!(ctx.admin, "Assigner", [@assigns])
      alone!(ctx)

      BusinessUnit |> Ash.get!(ctx.unit, ctx.system) |> Ash.destroy!(ctx.system)
      assert_both_say(false, member, ctx)
    end
  end

  describe "the last administrator, through a team" do
    setup ctx do
      member = member!(ctx.admin, "Nothing", [])
      crew = team_with!(role!("Administrator", ctx), member, ctx)
      alone!(ctx)
      Map.merge(ctx, %{member: member, crew: crew})
    end

    test "cannot delete the team, and stays one", ctx do
      assert {:error, %Ash.Error.Invalid{} = error} =
               Ash.destroy(ctx.crew.team, actor: actor(ctx.member.user), tenant: ctx.tenant)

      assert Exception.message(error) =~ "keeps at least one person who can assign roles"
      assert_both_say(true, ctx.member, ctx)
    end

    test "is none once a system actor deleted it, and nobody in the organization is", ctx do
      Ash.destroy!(ctx.crew.team, ctx.system)
      assert_both_say(false, ctx.member, ctx)

      assert {:error, %Ash.Error.Forbidden{}} =
               UserRole.assign(
                 %{
                   user_id: ctx.member.user.id,
                   role_id: role!("Administrator", ctx).id,
                   scoping_business_unit_id: ctx.unit
                 },
                 actor: actor(ctx.member.user),
                 tenant: ctx.tenant
               )
    end
  end
end
