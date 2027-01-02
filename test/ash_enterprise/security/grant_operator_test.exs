defmodule AshEnterprise.Security.GrantOperatorTest do
  @moduledoc """
  `mix ash_enterprise.platform.grant_operator` checks who holds the role first
  (`AshEnterprise.Security.OperatorRoleHolders`). SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: true

  import AshEnterprise.Test.DailyFixtures

  alias AshEnterprise.Accounts.{Team, TeamMembership}
  alias AshEnterprise.Audit.EventLog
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

  alias AshEnterprise.Security.Validations.OperatorRoleNeedsOperator
  alias Mix.Tasks.AshEnterprise.Platform.GrantOperator

  require Ash.Query

  setup do
    admin = tenant!()

    %{
      admin: admin,
      named: member!(admin, "Named", []),
      other: member!(admin, "Other", []),
      unit: admin.user.owning_business_unit_id
    }
  end

  describe "the command checks who holds the role first:" do
    setup ctx, do: %{role: role!(ctx)}

    test "a person", ctx do
      assign!(ctx, ctx.other)
      assert refusal(ctx) =~ ctx.other.email

      {:ok, _user} =
        Ash.update(ctx.other.user, %{}, [action: :deactivate] ++ as(ctx.admin))

      assert refusal(ctx) =~ ctx.other.email
    end

    test "a person, for a time", ctx do
      soon = DateTime.add(DateTime.utc_now(), 1, :hour)
      assign!(ctx, ctx.other, valid_until: soon)
      assert refusal(ctx) =~ "#{ctx.other.email} (until #{DateTime.to_iso8601(soon)})"
    end

    test "a person, beside the one named", ctx do
      assign!(ctx, ctx.named)
      assign!(ctx, ctx.other)
      refused = refusal(ctx)
      assert refused =~ "* #{ctx.other.email}"
      refute refused =~ "* #{ctx.named.email}"
    end

    test "a team", ctx do
      team = team!(ctx)
      give!(ctx, team)
      assert refusal(ctx) =~ "the team #{team.name}, with no members"

      join!(ctx, team, ctx.named)
      assert refusal(ctx) =~ "the team #{team.name}, with #{ctx.named.email}"

      join!(ctx, team, ctx.other)
      refused = refusal(ctx)
      assert refused =~ ctx.named.email and refused =~ ctx.other.email

      :ok = Ash.destroy(team, as(ctx.admin))
      assert refusal(ctx) =~ "the team #{team.name} (deleted), with"
    end

    test "an automation principal", ctx do
      principal = hd(AutomationPrincipal.names())
      create!(ctx, AutomationRole, %{principal: principal}, ctx.admin)
      assert refusal(ctx) =~ "the automation principal #{principal}"
    end

    test "a person, in a deleted role", ctx do
      assign!(ctx, ctx.other)
      :ok = Ash.destroy(ctx.role, by_system(ctx))
      assert refusal(ctx) =~ ctx.other.email
    end

    test "a person, in a role with one of the privileges", ctx do
      assign!(ctx, ctx.other)

      privilege!(ctx, ctx.role)
      assert refusal(ctx) =~ ctx.other.email
    end

    test "a person, in a role that was emptied", ctx do
      Seeder.grant_platform_operator(ctx.named.user)
      Seeder.grant_platform_operator(ctx.other.user)
      empty!(ctx)
      assert refusal(ctx) =~ ctx.other.email
    end
  end

  test "it says what to do, and works once that is done", ctx do
    ctx = Map.put(ctx, :role, role!(ctx))
    held = assign!(ctx, ctx.other)
    refused = refusal(ctx)
    assert refused =~ "Nothing was written."
    assert refused =~ "Take the role away from them"

    :ok = Ash.destroy(held, as(ctx.admin))
    assert %{granted: granted} = Seeder.grant_platform_operator(ctx.named.user)
    assert granted > 0
    assert operators(ctx) == [:named]
  end

  describe "the command goes on working" do
    test "for a role nobody holds, or only the person named", ctx do
      role = role!(ctx)
      assert %{role: %{id: id}} = Seeder.grant_platform_operator(ctx.named.user)
      assert id == role.id
      assert operators(ctx) == [:named]

      empty!(Map.put(ctx, :role, role))
      assert operators(ctx) == []
      Seeder.grant_platform_operator(ctx.named.user)
      assert operators(ctx) == [:named]
    end

    test "for the same person again, and for a second one beside them", ctx do
      for _again <- 1..2, do: Seeder.grant_platform_operator(ctx.named.user)
      assert operators(ctx) == [:named]

      Seeder.grant_platform_operator(ctx.other.user)
      Seeder.grant_platform_operator(ctx.named.user)
      assert operators(ctx) == [:named, :other]
    end

    test "when an assignment of somebody else's has ended, which stays ended", ctx do
      ctx = Map.put(ctx, :role, role!(ctx))
      held = assign!(ctx, ctx.other)
      held = end!(ctx, held)

      Seeder.grant_platform_operator(ctx.named.user)
      assert operators(ctx) == [:named]

      assert {:error, error} =
               Ash.update(held, %{valid_until: nil}, [action: :set_valid_until] ++ as(ctx.admin))

      assert Exception.message(error) =~ "only the platform operator"
    end

    test "when no operator is left: removed, ended, or the role deleted", ctx do
      %{role: role} = Seeder.grant_platform_operator(ctx.named.user)
      ctx = Map.put(ctx, :role, role)

      :ok = ctx |> held!(ctx.named) |> Ash.destroy(as(ctx.admin))
      assert operators(ctx) == []
      Seeder.grant_platform_operator(ctx.named.user)
      assert operators(ctx) == [:named]

      end!(ctx, held!(ctx, ctx.named))
      assert operators(ctx) == []
      Seeder.grant_platform_operator(ctx.named.user)
      assert operators(ctx) == [:named]
      assert held!(ctx, ctx.named).valid_until == nil

      :ok = ctx |> held!(ctx.named) |> Ash.destroy(as(ctx.admin))
      :ok = Ash.destroy(role, by_system(ctx))
      assert %{role: %{id: id}} = Seeder.grant_platform_operator(ctx.other.user)
      assert id == role.id
      assert operators(ctx) == [:other]
      assert [%{archived_at: nil}] = roles(ctx)
    end

    test "and keeps an end that is still to come", ctx do
      Seeder.grant_platform_operator(ctx.named.user)
      soon = DateTime.add(DateTime.utc_now(), 1, :hour)

      {:ok, _held} =
        ctx
        |> held!(ctx.named)
        |> Ash.update(%{valid_until: soon}, [action: :set_valid_until] ++ as(ctx.admin))

      Seeder.grant_platform_operator(ctx.named.user)
      assert held!(ctx, ctx.named).valid_until == soon
    end
  end

  describe "the command refuses" do
    test "a person in no business unit, and one who does not exist", ctx do
      before = written(ctx)

      assert_raise ArgumentError, ~r/must belong to a business unit/, fn ->
        Seeder.grant_platform_operator(%{ctx.named.user | owning_business_unit_id: nil})
      end

      assert_raise Ash.Error.Invalid, fn ->
        Seeder.grant_platform_operator(%{ctx.named.user | id: Ash.UUID.generate()})
      end

      assert written(ctx) == before
      assert roles(ctx) == []
    end

    test "an unknown address, and none", ctx do
      unknown = "nobody-#{System.unique_integer([:positive])}@example.test"

      assert_raise Mix.Error, ~r/no user with email/, fn ->
        GrantOperator.run(["--email", unknown])
      end

      assert_raise Mix.Error, ~r/--email <user> is required/, fn -> GrantOperator.run([]) end
      assert roles(ctx) == []
    end

    test "in the words of the refusal, at the terminal", ctx do
      ctx = Map.put(ctx, :role, role!(ctx))
      assign!(ctx, ctx.other)

      assert_raise Mix.Error, ~r/somebody else already holds the Platform Operator role/, fn ->
        GrantOperator.run(["--email", ctx.named.email])
      end

      assert operators(ctx) == []
    end

    test "before anything else is written, and tidies the Administrator role once it runs", ctx do
      ctx = Map.put(ctx, :role, role!(ctx))
      held = assign!(ctx, ctx.other)
      administrator = role_named!(ctx, "Administrator")
      privilege!(ctx, administrator)
      before = written(ctx)

      assert_raise Mix.Error, ~r/Nothing was written/, fn ->
        GrantOperator.run(["--email", ctx.named.email])
      end

      assert written(ctx) == before
      assert OperatorRoleNeedsOperator.operator_only?([administrator.id], ctx.admin.tenant)

      :ok = Ash.destroy(held, as(ctx.admin))
      GrantOperator.run(["--email", ctx.named.email])
      assert operators(ctx) == [:named]
      refute OperatorRoleNeedsOperator.operator_only?([administrator.id], ctx.admin.tenant)
    end
  end

  test "a prepared assignment is checked again when it is written", ctx do
    ctx = Map.put(ctx, :role, role!(ctx))
    ended = end!(ctx, assign!(ctx, ctx.other))
    third = member!(ctx.admin, "Third", [])

    prepared =
      for {resource, attrs} <- [
            {UserRole, %{user_id: third.user.id}},
            {TeamRole, %{team_id: team!(ctx).id}},
            {AutomationRole, %{principal: hd(AutomationPrincipal.names())}}
          ] do
        Ash.Changeset.for_create(resource, :assign, attrs(ctx, attrs), as(ctx.admin))
      end

    longer =
      Ash.Changeset.for_update(ended, :set_valid_until, %{valid_until: nil}, as(ctx.admin))

    assert Enum.all?([longer | prepared], & &1.valid?)
    Seeder.grant_platform_operator(ctx.named.user)

    for changeset <- prepared, do: assert(asked_again?(Ash.create(changeset)))
    assert asked_again?(Ash.update(longer))
    assert operators(ctx) == [:named]
  end

  defp asked_again?({:error, error}),
    do: Exception.message(error) =~ "only the platform operator assigns a role"

  defp asked_again?(_written), do: false

  # The refusal, having checked that nothing was written.
  defp refusal(ctx) do
    before = written(ctx)
    operators = operators(ctx)

    error =
      assert_raise ArgumentError, fn -> Seeder.grant_platform_operator(ctx.named.user) end

    assert written(ctx) == before
    assert operators(ctx) == operators
    error.message
  end

  # Everything the command could write: the tenant's audit log, its grants (the bulk path is
  # outside the log) and the role itself.
  defp written(ctx) do
    opts = [authorize?: false, tenant: ctx.admin.tenant]

    {Ash.count!(EventLog, opts), Ash.count!(RolePrivilege, opts), Ash.count!(UserRole, opts),
     Enum.map(roles(ctx), &{&1.id, &1.archived_at, &1.version_number})}
  end

  defp operators(ctx) do
    for key <- [:named, :other],
        user = Ash.get!(AshEnterprise.Accounts.User, ctx[key].user.id, authorize?: false),
        Authority.operator?(actor(user)),
        do: key
  end

  defp roles(ctx) do
    Role
    |> Ash.Query.for_read(:history, %{}, authorize?: false, tenant: ctx.admin.tenant)
    |> Ash.Query.filter(name == "Platform Operator")
    |> Ash.read!()
  end

  defp role!(ctx) do
    Ash.create!(
      Role,
      %{name: "Platform Operator", owning_business_unit_id: ctx.unit},
      as(ctx.admin)
    )
  end

  defp role_named!(ctx, name) do
    Role
    |> Ash.Query.filter(name == ^name)
    |> Ash.read_one!(authorize?: false, tenant: ctx.admin.tenant)
  end

  defp privilege!(ctx, role) do
    privilege =
      Privilege
      |> Ash.Query.filter(resource_name == ^inspect(Scope) and access_right == :read)
      |> Ash.read_one!(authorize?: false)

    Ash.create!(
      RolePrivilege,
      %{role_id: role.id, privilege_id: privilege.id, depth: :global},
      actor: SystemActor.seed(),
      tenant: ctx.admin.tenant
    )
  end

  defp empty!(ctx) do
    RolePrivilege
    |> Ash.Query.filter(role_id == ^role_id(ctx))
    |> Ash.read!(authorize?: false, tenant: ctx.admin.tenant)
    |> Enum.each(&(:ok = Ash.destroy(&1, as(ctx.admin))))
  end

  defp role_id(%{role: role}), do: role.id

  defp held!(ctx, person) do
    UserRole
    |> Ash.Query.filter(user_id == ^person.user.id and role.name == "Platform Operator")
    |> Ash.read_one!(authorize?: false, tenant: ctx.admin.tenant)
  end

  defp end!(ctx, held) do
    past = DateTime.add(DateTime.utc_now(), -1, :minute)
    Ash.update!(held, %{valid_until: past}, [action: :set_valid_until] ++ as(ctx.admin))
  end

  defp assign!(ctx, person, attrs \\ []),
    do: create!(ctx, UserRole, Enum.into(attrs, %{user_id: person.user.id}), ctx.admin)

  defp give!(ctx, team), do: create!(ctx, TeamRole, %{team_id: team.id}, ctx.admin)

  defp create!(ctx, resource, attrs, person),
    do: Ash.create!(resource, attrs(ctx, attrs), [action: :assign] ++ as(person))

  defp attrs(ctx, attrs),
    do: Map.merge(%{role_id: role_id(ctx), scoping_business_unit_id: ctx.unit}, attrs)

  defp join!(ctx, team, person),
    do: Ash.create!(TeamMembership, %{user_id: person.user.id, team_id: team.id}, as(ctx.admin))

  defp team!(ctx) do
    Ash.create!(
      Team,
      %{name: "Team #{System.unique_integer([:positive])}", owning_business_unit_id: ctx.unit},
      actor: SystemActor.seed(),
      tenant: ctx.admin.tenant
    )
  end

  # No person deletes a built-in role; one may have been deleted before that was refused.
  defp by_system(ctx), do: [actor: SystemActor.seed(), tenant: ctx.admin.tenant]

  defp as(person), do: [actor: person.actor, tenant: person.tenant]
end
