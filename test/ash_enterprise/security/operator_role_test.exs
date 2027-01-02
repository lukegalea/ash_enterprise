defmodule AshEnterprise.Security.OperatorRoleTest do
  @moduledoc """
  Only the platform operator assigns a role with operator-only privileges
  (`AshEnterprise.Security.Validations.OperatorRoleNeedsOperator`). SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: true

  import AshEnterprise.Test.DailyFixtures

  alias AshEnterprise.Accounts.{Team, TeamMembership}
  alias AshEnterprise.Erasure.Scope
  alias AshEnterprise.Execution.Authority
  alias AshEnterprise.Platform.{AutomationPrincipal, Seeder, SystemActor}

  alias AshEnterprise.Security.{
    AutomationRole,
    Privilege,
    Role,
    RolePrivilege,
    TeamRole,
    UserRole
  }

  require Ash.Query

  @words "only the platform operator"

  setup do
    admin = tenant!()
    staff = member!(admin, "Staff", [])
    person = member!(admin, "Person", [])
    Seeder.grant_platform_operator(staff.user)

    # The tenant's administrator role is what lets a person write assignments at all.
    assign!(staff.user, role!(admin, "Administrator"), admin)
    operator = %{staff | actor: actor(staff.user)}

    %{
      admin: admin,
      operator: operator,
      person: person,
      role: role!(admin, "Platform Operator"),
      unit: admin.user.owning_business_unit_id
    }
  end

  describe "a role with operator-only privileges" do
    test "is assigned to a person by the platform operator and by nobody else", ctx do
      input = assignment(ctx, user_id: ctx.person.user.id)

      assert refused?(create(UserRole, :assign, input, ctx.admin))
      refute Authority.operator?(actor(ctx.person.user))

      assert {:ok, _assignment} = create(UserRole, :assign, input, ctx.operator)
      assert Authority.operator?(actor(ctx.person.user))
    end

    test "is not assigned by the process engine", ctx do
      input = assignment(ctx, user_id: ctx.person.user.id)

      for authorize? <- [true, false] do
        assert refused?(
                 Ash.create(UserRole, input,
                   action: :assign,
                   actor: SystemActor.process(),
                   tenant: ctx.admin.tenant,
                   authorize?: authorize?
                 )
               )
      end

      assert {:ok, _assignment} =
               Ash.create(UserRole, input,
                 action: :assign,
                 actor: SystemActor.seed(),
                 tenant: ctx.admin.tenant
               )
    end

    test "is not assigned by someone acting as the platform operator", ctx do
      acting = AshPlatform.Attribution.acting_as(ctx.operator.actor, ctx.admin.user)
      refute Authority.operator?(acting)

      assert refused?(
               create(UserRole, :assign, assignment(ctx, user_id: ctx.person.user.id), %{
                 ctx.operator
                 | actor: acting
               })
             )
    end

    test "cannot be asked for through a governed assignment by anyone else", ctx do
      assert {:ok, %{status: :rejected}} = request(ctx, ctx.admin)
      assert {:ok, %{status: :awaiting_approval}} = request(ctx, ctx.operator)
    end

    test "is given to a team by the platform operator and by nobody else", ctx do
      input = assignment(ctx, team_id: team!(ctx).id)
      assert refused?(create(TeamRole, :assign, input, ctx.admin))
      assert {:ok, _assignment} = create(TeamRole, :assign, input, ctx.operator)
    end

    test "is given to an automation principal by the platform operator alone", ctx do
      input = assignment(ctx, principal: hd(AutomationPrincipal.names()))
      assert refused?(create(AutomationRole, :assign, input, ctx.admin))
      assert {:ok, _assignment} = create(AutomationRole, :assign, input, ctx.operator)
    end

    test "reaches people through a team the platform operator fills", ctx do
      team = team!(ctx)
      input = %{user_id: ctx.person.user.id, team_id: team.id}
      held = held!(ctx, team)

      assert refused?(create(TeamMembership, :create, input, ctx.admin))

      # Ended, the team hands nothing on, and filling it is the administrator's again.
      assert {:ok, held} = end!(held, ctx.admin)
      assert {:ok, _membership} = create(TeamMembership, :create, input, ctx.admin)
      assert refused?(update(held, :set_valid_until, %{valid_until: nil}, ctx.admin))
      refute Authority.operator?(actor(ctx.person.user))
    end

    test "comes back with a deleted team when the platform operator restores it", ctx do
      team = team!(ctx)
      held!(ctx, team)
      :ok = Ash.destroy(team, actor: ctx.admin.actor, tenant: ctx.admin.tenant)

      [deleted] =
        Team
        |> Ash.Query.for_read(:archived)
        |> Ash.Query.filter(id == ^team.id)
        |> Ash.read!(authorize?: false, tenant: ctx.admin.tenant)

      assert refused?(update(deleted, :restore, %{}, ctx.admin))
      assert {:ok, _team} = update(deleted, :restore, %{}, ctx.operator)
    end

    test "comes back when the platform operator restores it, and the restore is marked for review",
         ctx do
      role = reader!(ctx)
      privilege = privilege!(Scope, :read)
      system = [actor: SystemActor.seed(), tenant: ctx.admin.tenant]

      Ash.create!(
        RolePrivilege,
        %{role_id: role.id, privilege_id: privilege.id, depth: :global},
        system
      )

      :ok = Ash.destroy(role, actor: ctx.admin.actor, tenant: ctx.admin.tenant)
      deleted = Role.get_archived!(role.id, system)

      assert refused?(update(deleted, :restore, %{}, ctx.admin))
      assert {:ok, _role} = update(deleted, :restore, %{}, ctx.operator)
      assert role!(ctx.admin, "Reader")

      assert [%{metadata: %{"privileged" => true, "role_name" => "Reader"}}] =
               AshEnterprise.Audit.EventLog
               |> Ash.Query.filter(record_id == ^role.id and action == :restore)
               |> Ash.read!(authorize?: false, tenant: ctx.admin.tenant)
    end

    test "is made to last longer by the platform operator, and shorter by anyone who may write it",
         ctx do
      soon = DateTime.add(DateTime.utc_now(), 1, :hour)
      later = DateTime.add(soon, 1, :hour)

      held =
        create!(
          UserRole,
          :assign,
          assignment(ctx, user_id: ctx.person.user.id, valid_until: later),
          ctx.operator
        )

      assert {:ok, held} = update(held, :set_valid_until, %{valid_until: soon}, ctx.admin)
      assert refused?(update(held, :set_valid_until, %{valid_until: later}, ctx.admin))
      assert refused?(update(held, :set_valid_until, %{valid_until: nil}, ctx.admin))
      assert {:ok, held} = update(held, :set_valid_until, %{valid_until: later}, ctx.operator)

      # An ended one is not brought back either.
      assert {:ok, held} = end!(held, ctx.admin)
      assert refused?(update(held, :set_valid_until, %{valid_until: later}, ctx.admin))
    end

    test "is taken away by the tenant's administrator", ctx do
      team = team!(ctx)
      held = held!(ctx, team)

      member =
        create!(
          TeamMembership,
          :create,
          %{user_id: ctx.person.user.id, team_id: team.id},
          ctx.operator
        )

      direct =
        create!(UserRole, :assign, assignment(ctx, user_id: ctx.person.user.id), ctx.operator)

      for row <- [member, held, direct],
          do: assert(:ok = Ash.destroy(row, actor: ctx.admin.actor, tenant: ctx.admin.tenant))

      refute Authority.operator?(actor(ctx.person.user))
    end
  end

  test "a role without them is assigned as before, by an administrator and the engine", ctx do
    reader = reader!(ctx)
    input = %{assignment(ctx, user_id: ctx.person.user.id) | role_id: reader.id}
    team = team!(ctx)

    assert {:ok, held} = create(UserRole, :assign, input, ctx.admin)
    later = DateTime.add(DateTime.utc_now(), 1, :hour)
    assert {:ok, held} = update(held, :set_valid_until, %{valid_until: later}, ctx.admin)
    assert {:ok, _held} = update(held, :set_valid_until, %{valid_until: nil}, ctx.admin)

    team_input = %{assignment(ctx, team_id: team.id) | role_id: reader.id}
    assert {:ok, _held} = create(TeamRole, :assign, team_input, ctx.admin)
    member = %{user_id: ctx.person.user.id, team_id: team.id}
    assert {:ok, _member} = create(TeamMembership, :create, member, ctx.admin)

    other = member!(ctx.admin, "Other", [])

    assert {:ok, _held} =
             Ash.create(UserRole, %{input | user_id: other.user.id},
               action: :assign,
               actor: SystemActor.process(),
               tenant: ctx.admin.tenant
             )
  end

  # A lower depth on a privilege that is there already takes access away without a delete.
  test "the seeder's bulk path narrows no grant for a person", ctx do
    administrator = role!(ctx.admin, "Administrator")
    privilege = privilege!(UserRole, :create)
    input = %{role_id: administrator.id, privilege_id: privilege.id, depth: :basic}

    for person <- [ctx.admin, ctx.operator] do
      assert {:error, %Ash.Error.Forbidden{}} =
               create(RolePrivilege, seeder_action(), input, person)
    end

    assert AshEnterprise.Security.RoleAssigners.standing(ctx.admin.tenant) == :open_ended
  end

  describe "an operator-only privilege" do
    test "is added to a role, or widened, by a system actor alone", ctx do
      privilege = privilege!(Scope, :read)
      reader = reader!(ctx)
      input = %{role_id: reader.id, privilege_id: privilege.id, depth: :global}

      for person <- [ctx.admin, ctx.operator] do
        assert {:error, error} = create(RolePrivilege, :create, input, person)
        assert Exception.message(error) =~ "reserved for the platform operator"

        # The seeder's bulk path is no person's.
        assert {:error, %Ash.Error.Forbidden{}} =
                 create(RolePrivilege, seeder_action(), input, person)
      end

      grant =
        RolePrivilege
        |> Ash.Query.filter(role_id == ^ctx.role.id)
        |> Ash.read!(authorize?: false, tenant: ctx.admin.tenant)
        |> hd()

      assert {:error, error} = update(grant, :update, %{depth: :global}, ctx.admin)
      assert Exception.message(error) =~ "reserved for the platform operator"
    end
  end

  defp refused?({:error, error}),
    do: Exception.message(error) =~ @words

  defp refused?(_written), do: false

  defp create(resource, action, input, person),
    do: Ash.create(resource, input, action: action, actor: person.actor, tenant: person.tenant)

  defp create!(resource, action, input, person) do
    {:ok, row} = create(resource, action, input, person)
    row
  end

  defp update(row, action, input, person),
    do: Ash.update(row, input, action: action, actor: person.actor, tenant: person.tenant)

  defp end!(row, person) do
    past = DateTime.add(DateTime.utc_now(), -1, :minute)
    {:ok, _row} = update(row, :set_valid_until, %{valid_until: past}, person)
  end

  defp assignment(ctx, attrs),
    do: Enum.into(attrs, %{role_id: ctx.role.id, scoping_business_unit_id: ctx.unit})

  defp assign!(user, role, admin) do
    Ash.create!(
      UserRole,
      %{
        user_id: user.id,
        role_id: role.id,
        scoping_business_unit_id: admin.user.owning_business_unit_id
      },
      action: :assign,
      actor: SystemActor.seed(),
      tenant: admin.tenant
    )
  end

  defp held!(ctx, team),
    do: create!(TeamRole, :assign, assignment(ctx, team_id: team.id), ctx.operator)

  defp team!(ctx) do
    Ash.create!(
      Team,
      %{name: "Team #{System.unique_integer([:positive])}", owning_business_unit_id: ctx.unit},
      actor: SystemActor.seed(),
      tenant: ctx.admin.tenant
    )
  end

  defp role!(admin, name) do
    Role
    |> Ash.Query.filter(name == ^name)
    |> Ash.read_one!(authorize?: false, tenant: admin.tenant)
  end

  defp reader!(ctx) do
    member!(ctx.admin, "Reader", [{Team, :read, :global}])
    role!(ctx.admin, "Reader")
  end

  defp privilege!(resource, right) do
    name = inspect(resource)

    Privilege
    |> Ash.Query.filter(resource_name == ^name and access_right == ^right)
    |> Ash.read_one!(authorize?: false)
  end

  defp seeder_action do
    RolePrivilege
    |> Ash.Resource.Info.actions()
    |> Enum.find(&(&1.type == :create and &1.name != :create))
    |> Map.fetch!(:name)
  end

  defp request(ctx, person) do
    AshEnterprise.Execution.invoke(
      AshAgent.Invocation.Target.name(UserRole, :assign_governed),
      %{
        "user_id" => ctx.person.user.id,
        "role_id" => ctx.role.id,
        "scoping_business_unit_id" => ctx.unit
      },
      %{key: "SYNTHETIC:#{person.user.id}"},
      actor: person.actor,
      tenant: person.tenant
    )
  end
end
