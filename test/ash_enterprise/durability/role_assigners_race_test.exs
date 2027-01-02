defmodule AshEnterprise.Durability.RoleAssignersRaceTest do
  @moduledoc """
  Two administrators who remove each other at once take turns on the tenant's audit lock, so
  the second sees what the first wrote and is refused: one of them is left. SYNTHETIC.
  """

  # Serial: the writes commit to the one database, outside the sandbox.
  use AshEnterprise.DurabilityCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [member!: 3, tenant!: 0]

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Security.{RoleAssigners, UserRole}

  require Ash.Query

  @can [
    {UserRole, :create, :global},
    {UserRole, :delete, :global},
    {User, :write, :global}
  ]

  setup do
    admin = tenant!()
    %{admin: admin, other: member!(admin, "Other administrator", @can)}
  end

  defp remove(by, whom) do
    fn ->
      UserRole
      |> Ash.Query.filter(user_id == ^whom.user.id)
      |> Ash.read_one!(authorize?: false, tenant: by.tenant)
      |> Ash.destroy(actor: by.actor, tenant: by.tenant)
    end
  end

  defp deactivate(by, whom) do
    fn -> Ash.update(whom.user, %{}, action: :deactivate, actor: by.actor) end
  end

  test "each other's assignment: the second is refused", %{admin: admin, other: other} do
    assert {:ok, {:error, error}} =
             in_turn(admin.tenant, remove(admin, other), remove(other, admin))

    assert Exception.message(error) =~ "at least one person who can assign roles"
    assert RoleAssigners.standing(admin.tenant) == :open_ended
  end

  # An account is in no tenant: a deactivation that names none takes another lock for its own
  # event, so only the rule makes it wait for the removal.
  test "one's assignment and the other's account: the second is refused", ctx do
    %{admin: admin, other: other} = ctx

    removed = fn -> {remove(other, admin).(), :removed} end
    assert {:error, error} = before_commit(removed, deactivate(admin, other))

    assert Exception.message(error) =~ "at least one person who can assign roles"
    assert RoleAssigners.standing(admin.tenant) == :open_ended
  end
end
