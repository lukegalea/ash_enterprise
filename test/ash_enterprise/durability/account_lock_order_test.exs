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

  require Ash.Query

  alias AshEnterprise.Accounts.{ApiKey, BusinessUnit, Offboarding}
  alias AshEnterprise.Automation.Occurrence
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

  @tag timeout: 300_000
  test "leavers' API keys revoked beside account writes: every write is done" do
    admin = tenant!()

    Compliance.publish_policy!("acceptable-use", "SYNTHETIC policy", "SYNTHETIC text",
      actor: admin.actor,
      tenant: admin.tenant
    )

    leavers = for n <- 1..2, do: leaver!(admin, "Leaver #{n}")
    people = for n <- 1..3, do: member!(admin, "Colleague #{n}", []).user
    unit = admin.user.owning_business_unit_id

    results =
      race(
        5,
        fn
          index when index < 2 -> revocations(Enum.at(leavers, index), admin.tenant)
          index -> writes(Enum.at(people, index - 2), admin.actor, [unit, unit])
        end,
        240_000
      )

    assert List.flatten(results) == []
  end

  # Somebody deactivated, with their offboarding recorded and nothing revoked yet.
  defp leaver!(admin, name) do
    user = member!(admin, name, []).user

    Ash.create!(
      ApiKey,
      %{
        user_id: user.id,
        name: "SYNTHETIC",
        expires_at: DateTime.add(DateTime.utc_now(), 1, :day)
      },
      action: :issue,
      authorize?: false
    )

    Ash.update!(user, %{}, action: :deactivate, actor: admin.actor)

    occurrence =
      Occurrence
      |> Ash.Query.filter(type == "user.deactivated" and subject == ^user.id)
      |> Ash.read_one!(authorize?: false, tenant: admin.tenant)

    Ash.create!(Offboarding, %{occurrence_id: occurrence.id},
      action: :record,
      authorize?: false,
      tenant: admin.tenant
    )
  end

  # Each round has a live key to archive, which is what writes the event of no tenant. An
  # inactive person is issued none, so the one they had is put back as it was.
  defp revocations(offboarding, tenant) do
    {_offboarding, refused} =
      Enum.reduce(1..@rounds, {offboarding, []}, fn _round, {offboarding, refused} ->
        Repo.query!("UPDATE api_keys SET archived_at = NULL WHERE user_id = $1", [
          Ecto.UUID.dump!(offboarding.leaver_id)
        ])

        before = offboarding.api_keys_revoked

        case Ash.update(offboarding, %{}, action: :revoke, authorize?: false, tenant: tenant) do
          {:ok, %{api_keys_revoked: now} = offboarding} when now > before ->
            {offboarding, refused}

          {:ok, offboarding} ->
            {offboarding, [{:revoke, :no_key} | refused]}

          {:error, error} ->
            {offboarding, [{:revoke, Exception.message(error)} | refused]}
        end
      end)

    refused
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
