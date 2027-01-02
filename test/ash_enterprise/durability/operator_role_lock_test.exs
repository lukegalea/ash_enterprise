defmodule AshEnterprise.Durability.OperatorRoleLockTest do
  @moduledoc """
  The command that makes a person the platform operator and an assignment of the same role
  take turns on the tenant's audit lock, so the second sees what the first wrote: only one of
  the two goes through, whichever comes first. SYNTHETIC data only.
  """

  # Serial: the writes commit to the one database, outside the sandbox.
  use AshEnterprise.DurabilityCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [actor: 1, member!: 3, tenant!: 0]

  alias AshEnterprise.Execution.Authority
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Security.{Role, UserRole}

  setup do
    admin = tenant!()
    unit = admin.user.owning_business_unit_id
    opts = [actor: admin.actor, tenant: admin.tenant]
    named = member!(admin, "Named", [])
    other = member!(admin, "Other", [])

    role =
      Ash.create!(Role, %{name: "Platform Operator", owning_business_unit_id: unit}, opts)

    assign = fn ->
      Ash.create(
        UserRole,
        %{user_id: other.user.id, role_id: role.id, scoping_business_unit_id: unit},
        [action: :assign] ++ opts
      )
    end

    grant = fn ->
      try do
        {:ok, Seeder.grant_platform_operator(named.user)}
      rescue
        error in ArgumentError -> {:error, error}
      end
    end

    %{tenant: admin.tenant, named: named, other: other, assign: assign, grant: grant}
  end

  test "the command first: the assignment is refused", ctx do
    assert {{:ok, _granted}, {:error, error}} = in_turn(ctx.tenant, ctx.grant, ctx.assign)
    assert Exception.message(error) =~ "only the platform operator assigns a role"
    assert operators(ctx) == {true, false}
  end

  test "the assignment first: the command is refused", ctx do
    assert {{:ok, _held}, {:error, error}} = in_turn(ctx.tenant, ctx.assign, ctx.grant)
    assert Exception.message(error) =~ ctx.other.email
    assert operators(ctx) == {false, false}
  end

  defp operators(ctx),
    do: {Authority.operator?(actor(ctx.named.user)), Authority.operator?(actor(ctx.other.user))}
end
