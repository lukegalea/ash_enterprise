defmodule AshEnterprise.Durability.AccountLockOrderTest do
  @moduledoc """
  Account writes that name no tenant take the organization's audit lock and then the one of
  their own event, all in that order
  (`AshEnterprise.Accounts.Changes.TenantLockFirst`), so none of them waits for another that
  waits for it. SYNTHETIC.
  """

  # Serial: the writes commit to the one database, outside the sandbox.
  use AshEnterprise.DurabilityCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [member!: 3, tenant!: 0]

  alias AshEnterprise.Accounts.BusinessUnit
  alias AshEnterprise.Compliance

  @writers 6
  @rounds 20

  @tag timeout: 300_000
  test "people deactivated, activated and moved at once: every write is done" do
    admin = tenant!()
    opts = [actor: admin.actor, tenant: admin.tenant]
    root = admin.user.owning_business_unit_id

    # With a policy in force, activating or moving a person records their standing in the
    # organization, under its lock.
    Compliance.publish_policy!("acceptable-use", "SYNTHETIC policy", "SYNTHETIC text", opts)

    branch =
      Ash.create!(BusinessUnit, %{name: "Branch", parent_business_unit_id: root}, opts)

    people = for n <- 1..@writers, do: member!(admin, "Member #{n}", []).user

    refused =
      @writers
      |> race(
        fn index -> writes(Enum.at(people, index), admin.actor, [branch.id, root]) end,
        240_000
      )
      |> List.flatten()

    assert refused == []
  end

  # Each writer works on a person of their own, so only the order of the locks is in question.
  defp writes(user, actor, units) do
    {_user, refused} =
      Enum.reduce(1..@rounds, {user, []}, fn round, acc ->
        unit = Enum.at(units, rem(round, 2))

        acc
        |> write(:deactivate, %{}, actor)
        |> write(:activate, %{}, actor)
        |> write(:assign_to_business_unit, %{owning_business_unit_id: unit}, actor)
      end)

    refused
  end

  defp write({user, refused}, action, input, actor) do
    case Ash.update(user, input, action: action, actor: actor) do
      {:ok, user} -> {user, refused}
      {:error, error} -> {user, [{action, Exception.message(error)} | refused]}
    end
  end
end
