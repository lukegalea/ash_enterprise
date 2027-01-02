defmodule AshEnterprise.Security.RoleDeletionGuardTest do
  @moduledoc """
  Built-in roles cannot be deleted, and an organization keeps at least one person who can
  assign roles: every act that would leave it with none is refused, whoever does it, and
  nothing is refused where nobody could before. A deleted role can be restored. SYNTHETIC.
  """

  use AshEnterprise.DataCase, async: true

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, tenant!: 1, member!: 3]

  alias AshEnterprise.Accounts.{BusinessUnit, Team, TeamMembership}
  alias AshEnterprise.Platform.{StarterRoles, SystemActor}
  alias AshEnterprise.Security.{Role, RoleAssigners, RolePrivilege, TeamRole, UserRole}
  alias AshEnterprise.Security.Validations.BuiltInRoleStays
  alias AshPlatform.Security.ActionReach

  require Ash.Query

  @kept "keeps at least one person who can assign roles"
  @assigns [{UserRole, :create, :global}]

  setup do
    admin = tenant!()

    %{
      admin: admin,
      opts: [actor: admin.actor, tenant: admin.tenant],
      system: [actor: SystemActor.seed(), tenant: admin.tenant],
      unit: admin.user.owning_business_unit_id,
      held: one!(UserRole, [user_id: admin.user.id], admin.tenant)
    }
  end

  defp one!(resource, filter, tenant) do
    resource
    |> Ash.Query.filter_input(filter)
    |> Ash.read_one!(authorize?: false, tenant: tenant)
  end

  defp role!(name, tenant), do: one!(Role, [name: name], tenant)

  defp refused(result, words \\ @kept) do
    assert {:error, %Ash.Error.Invalid{} = error} = result
    assert Exception.message(error) =~ words
  end

  defp set_end(held, ends_at, opts),
    do: Ash.update(held, %{valid_until: ends_at}, [action: :set_valid_until] ++ opts)

  defp in_days(days), do: DateTime.add(DateTime.utc_now(), days, :day)

  # A team that assigns roles, with `member` on it, and nobody else who does.
  defp team_only!(ctx, member) do
    team =
      Ash.create!(
        Team,
        %{name: "Owners", team_type: :owner, owning_business_unit_id: ctx.unit},
        ctx.opts
      )

    membership =
      TeamMembership.create!(%{team_id: team.id, user_id: member.user.id}, ctx.opts)

    team_role =
      TeamRole.assign!(
        %{team_id: team.id, role_id: role!("Administrator", ctx.admin.tenant).id},
        ctx.opts
      )

    Ash.destroy!(ctx.held, ctx.system)
    actor = AshEnterprise.Test.DailyFixtures.actor(member.user)

    %{
      team: team,
      membership: membership,
      team_role: team_role,
      opts: [actor: actor, tenant: ctx.admin.tenant]
    }
  end

  describe "a built-in role" do
    test "cannot be deleted, and the refusal says what to do instead", ctx do
      tenant!(operator?: true)
      names = ["Administrator" | Enum.map(StarterRoles.all(), & &1.name)]

      for name <- names do
        refused(
          Ash.destroy(role!(name, ctx.admin.tenant), ctx.opts),
          "Built-in roles cannot be deleted. Take the role away"
        )
      end
    end

    test "is every role the seeder makes" do
      operator = tenant!(operator?: true)
      roles = Ash.read!(Role, authorize?: false, tenant: operator.tenant)

      assert "Platform Operator" in Enum.map(roles, & &1.name)
      assert Enum.reject(roles, &BuiltInRoleStays.built_in?/1) == []
    end

    test "cannot be deleted in bulk", ctx do
      result =
        Role
        |> Ash.Query.filter(name == "Builder")
        |> Ash.bulk_destroy(
          :destroy,
          %{},
          [strategy: [:atomic, :atomic_batches, :stream], return_errors?: true] ++ ctx.opts
        )

      assert result.status == :error
      assert role!("Builder", ctx.admin.tenant)
    end

    test "may be deleted by a privileged system actor", ctx do
      assert :ok = Ash.destroy(role!("Administrator", ctx.admin.tenant), ctx.system)
      assert RoleAssigners.standing(ctx.admin.tenant) == :nobody
    end
  end

  describe "the name of a role the platform finds by its name" do
    test "stays: Administrator and Platform Operator" do
      admin = tenant!(operator?: true)
      opts = [actor: admin.actor, tenant: admin.tenant]

      for name <- ["Administrator", "Platform Operator"] do
        role = role!(name, admin.tenant)
        refused(Ash.update(role, %{name: "Former"}, opts), "keep their names")
        assert {:ok, _role} = Ash.update(role, %{description: "SYNTHETIC"}, opts)
      end

      assert {:ok, _role} =
               Ash.update(role!("Builder", admin.tenant), %{name: "Maker"}, opts)
    end
  end

  describe "the last person who can assign roles" do
    test "keeps the assignment", ctx do
      refused(Ash.destroy(ctx.held, ctx.opts))
      assert RoleAssigners.standing(ctx.admin.tenant) == :open_ended
    end

    test "keeps it in a bulk delete, with everyone else's", ctx do
      member!(ctx.admin, "Second assigner", @assigns)

      result =
        Ash.bulk_destroy(
          UserRole,
          :destroy,
          %{},
          [strategy: [:atomic, :atomic_batches, :stream], return_errors?: true] ++ ctx.opts
        )

      assert result.status == :error
      assert RoleAssigners.standing(ctx.admin.tenant) == :open_ended
    end

    test "is given no end, now or later", ctx do
      refused(set_end(ctx.held, in_days(-1), ctx.opts))
      refused(set_end(ctx.held, in_days(30), ctx.opts))
    end

    test "is given none by the same assignment made again either", ctx do
      again = Map.take(ctx.held, [:user_id, :role_id, :scoping_business_unit_id])

      for days <- [-1, 1] do
        refused(UserRole.assign(Map.put(again, :valid_until, in_days(days)), ctx.opts))
      end

      assert RoleAssigners.standing(ctx.admin.tenant) == :open_ended
      assert one!(UserRole, [id: ctx.held.id], ctx.admin.tenant).valid_until == nil

      # Made again as it is, or for somebody else, it is not refused.
      assert {:ok, _held} = UserRole.assign(again, ctx.opts)
      other = member!(ctx.admin, "Nothing", [])

      assert {:ok, _held} =
               UserRole.assign(
                 %{again | user_id: other.user.id} |> Map.put(:valid_until, in_days(1)),
                 ctx.opts
               )
    end

    test "keeps the privilege on the role", ctx do
      role = role!("Administrator", ctx.admin.tenant)

      grant =
        one!(
          RolePrivilege,
          [
            role_id: role.id,
            privilege: [resource_name: inspect(UserRole), access_right: :create]
          ],
          ctx.admin.tenant
        )

      refused(Ash.destroy(grant, ctx.opts))
    end

    test "is not deactivated or moved out of their unit", ctx do
      user = ctx.admin.user

      other =
        member!(ctx.admin, "Writes people", [{AshEnterprise.Accounts.User, :write, :global}])

      opts = [actor: other.actor, tenant: ctx.admin.tenant]

      refused(Ash.update(user, %{}, [action: :deactivate] ++ opts))

      refused(
        Ash.update(
          user,
          %{owning_business_unit_id: nil},
          [action: :assign_to_business_unit] ++ opts
        )
      )
    end

    test "keeps the business unit they are in", ctx do
      unit = Ash.get!(BusinessUnit, ctx.unit, ctx.system)
      refused(Ash.destroy(unit, ctx.opts))
    end

    test "keeps the role they hold it by", ctx do
      member!(ctx.admin, "Assigner", @assigns)
      Ash.destroy!(ctx.held, ctx.opts)

      refused(Ash.destroy(role!("Assigner", ctx.admin.tenant), ctx.opts))
    end

    test "keeps the team, the membership and the team's role", ctx do
      only = team_only!(ctx, member!(ctx.admin, "Nothing", []))

      refused(Ash.destroy(only.team, only.opts))
      refused(Ash.destroy(only.membership, only.opts))
      refused(Ash.destroy(only.team_role, only.opts))
      refused(set_end(only.team_role, in_days(30), only.opts))

      # The same assignment made again, this time with an end.
      refused(
        TeamRole.assign(
          Map.take(only.team_role, [:team_id, :role_id, :scoping_business_unit_id])
          |> Map.put(:valid_until, in_days(30)),
          only.opts
        )
      )

      assert RoleAssigners.standing(ctx.admin.tenant) == :open_ended
    end

    test "is not asked about when a privileged system actor does it", ctx do
      assert :ok = Ash.destroy(ctx.held, ctx.system)
      assert RoleAssigners.standing(ctx.admin.tenant) == :nobody
    end
  end

  describe "what is not refused" do
    test "anything, once somebody else can assign roles", ctx do
      member!(ctx.admin, "Second assigner", @assigns)
      assert :ok = Ash.destroy(ctx.held, ctx.opts)
    end

    test "somebody else's assignment, or a role that assigns nothing", ctx do
      plain = member!(ctx.admin, "Plain", [{Team, :read, :global}])

      assert :ok =
               Ash.destroy(one!(UserRole, [user_id: plain.user.id], ctx.admin.tenant), ctx.opts)

      assert :ok = Ash.destroy(role!("Plain", ctx.admin.tenant), ctx.opts)
    end

    test "a write in an organization where nobody can assign roles already", ctx do
      remover =
        member!(ctx.admin, "Removes", [{UserRole, :delete, :global}, {Role, :delete, :global}])

      Ash.destroy!(ctx.held, ctx.system)
      assert RoleAssigners.standing(ctx.admin.tenant) == :nobody

      held = one!(UserRole, [user_id: remover.user.id], ctx.admin.tenant)
      assert :ok = Ash.destroy(held, actor: remover.actor, tenant: ctx.admin.tenant)
    end

    test "a change of end where every assignment ends, but the removal of the last is", ctx do
      {:ok, held} = set_end(ctx.held, in_days(10), ctx.system)
      assert RoleAssigners.standing(ctx.admin.tenant) == :until

      assert {:ok, held} = set_end(held, in_days(5), ctx.opts)
      refused(set_end(held, in_days(-1), ctx.opts))
      refused(Ash.destroy(held, ctx.opts))
    end
  end

  describe "who counts" do
    test "an active person, by an assignment in force", ctx do
      second = member!(ctx.admin, "Second assigner", @assigns)
      Ash.update!(second.user, %{}, [action: :deactivate] ++ ctx.opts)
      refused(Ash.destroy(ctx.held, ctx.opts))

      third = member!(ctx.admin, "Third assigner", @assigns)
      held = one!(UserRole, [user_id: third.user.id], ctx.admin.tenant)
      {:ok, _ended} = set_end(held, in_days(-1), ctx.opts)
      refused(Ash.destroy(ctx.held, ctx.opts))
    end

    test "in this organization", ctx do
      tenant!()
      refused(Ash.destroy(ctx.held, ctx.opts))
    end
  end

  describe "restoring a role" do
    setup ctx do
      holder = member!(ctx.admin, "Reads teams", [{Team, :read, :global}])
      role = role!("Reads teams", ctx.admin.tenant)
      :ok = Ash.destroy(role, ctx.opts)
      %{role: role, holder: holder, deleted: Role.get_archived!(role.id, ctx.opts)}
    end

    test "brings it back under its name, with its privileges and assignments", ctx do
      assert {:ok, restored} = Role.restore(ctx.deleted, ctx.opts)
      assert {restored.name, restored.archived_at} == {"Reads teams", nil}
      assert role!("Reads teams", ctx.admin.tenant)

      context =
        AshEnterprise.Security.ActorContext.build(ctx.holder.user, tenant: ctx.admin.tenant)

      assert AshEnterprise.Security.ActorContext.grant(context, Team, :read).global?
    end

    test "is refused without write on roles, and to anyone but a person", ctx do
      reader = member!(ctx.admin, "Reads roles", [{Role, :read, :global}])

      for actor <- [reader.actor, SystemActor.oban(), SystemActor.seed()] do
        assert {:error, %Ash.Error.Forbidden{}} =
                 Role.restore(ctx.deleted, actor: actor, tenant: ctx.admin.tenant)
      end

      assert ActionReach.human_only?(Role, :restore)
    end

    test "is refused outside the window and for a role that is not deleted", ctx do
      long_ago = %{ctx.deleted | archived_at: in_days(-31)}
      refused(Role.restore(long_ago, ctx.opts), "restore window")

      live = role!("Builder", ctx.admin.tenant)
      refused(Role.restore(live, ctx.opts), "nothing to restore")
    end

    test "another organization does not find it", ctx do
      other = tenant!()

      assert {:error, _not_found} =
               Role.get_archived(ctx.role.id, actor: other.actor, tenant: other.tenant)
    end
  end
end
