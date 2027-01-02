defmodule AshEnterprise.Security.OperatorRoleHolders do
  @moduledoc """
  Who holds a role, for the command that gives the role its operator-only privileges
  (`AshEnterprise.Platform.Seeder.grant_platform_operator/1`): the command makes one named
  person the platform operator, and nobody else.

  `check/2` is `:ok` when the role is held by nobody but that person, or when it already makes
  its holders platform operators: it grants `write` at `:global` on an operator-only resource,
  which is what `AshEnterprise.Execution.Authority` calls one. The platform operator assigned
  it to them, so a second operator is added beside the first.

  Otherwise every other holder is named:

    * **a person** it is assigned to, whether their account is active or not;
    * **a team**, with its members, and also when it has none or is deleted: a team is not the
      person named, even when they are its only member;
    * **an automation principal.**

  An assignment with an end still to come is in force and counts. One that has ended, or was
  removed, hands nothing on and does not: only the platform operator makes it last again
  (`AshEnterprise.Security.Validations.OperatorRoleNeedsOperator`).

  Read inside the transaction that then writes the privileges, under the tenant's audit lock,
  which that validation takes too.
  """

  alias AshEnterprise.Accounts.{Team, TeamMembership, User}
  alias AshEnterprise.Security.{AutomationRole, Privilege, RolePrivilege, TeamRole, UserRole}

  require Ash.Query

  @doc "`:ok`, or the other holders of `role` in words, for the person at the terminal."
  @spec check(Ash.Resource.record(), Ash.Resource.record()) :: :ok | {:held, [String.t()]}
  def check(role, user) do
    opts = [authorize?: false, tenant: role.organization_id]

    with false <- makes_operators?(role, opts),
         [_ | _] = held <- people(role, user, opts) ++ teams(role, opts) ++ machines(role, opts) do
      {:held, held}
    else
      _nobody_else -> :ok
    end
  end

  defp makes_operators?(role, opts) do
    RolePrivilege
    |> Ash.Query.filter(
      role_id == ^role.id and depth == :global and privilege.access_right == :write and
        privilege.resource_name in ^Privilege.operator_only_resources()
    )
    |> Ash.exists?(opts)
  end

  defp people(role, user, opts) do
    for held <- in_force(UserRole, role, opts), held.user_id != user.id do
      name(held.user_id, opts) <> until(held)
    end
  end

  defp teams(role, opts) do
    for held <- in_force(TeamRole, role, opts) do
      members =
        TeamMembership
        |> Ash.Query.filter(team_id == ^held.team_id)
        |> Ash.read!(opts)
        |> Enum.map_join(", ", &name(&1.user_id, opts))

      "the team #{team_name(held.team_id, opts)}#{until(held)}, " <>
        if(members == "", do: "with no members", else: "with #{members}")
    end
  end

  defp machines(role, opts) do
    AutomationRole
    |> Ash.Query.filter(role_id == ^role.id)
    |> Ash.read!(opts)
    |> Enum.map(&"the automation principal #{&1.principal}")
  end

  # As `AshEnterprise.Security.ActorContext` counts them.
  defp in_force(resource, role, opts) do
    resource
    |> Ash.Query.filter(
      role_id == ^role.id and (is_nil(valid_until) or valid_until > ^DateTime.utc_now())
    )
    |> Ash.read!(opts)
  end

  defp name(user_id, opts) do
    case Ash.get(User, user_id, opts) do
      {:ok, user} -> to_string(user.email)
      {:error, _gone} -> "the person #{user_id}"
    end
  end

  # Any team, deleted or not, so its name is read past the archive.
  defp team_name(team_id, opts) do
    Team
    |> Ash.Query.for_read(:archived, %{}, opts)
    |> Ash.Query.filter(id == ^team_id)
    |> Ash.read_one!()
    |> case do
      nil -> Ash.get!(Team, team_id, opts).name
      deleted -> "#{deleted.name} (deleted)"
    end
  end

  defp until(%{valid_until: nil}), do: ""
  defp until(%{valid_until: ends_at}), do: " (until #{DateTime.to_iso8601(ends_at)})"
end
