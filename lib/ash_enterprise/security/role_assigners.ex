defmodule AshEnterprise.Security.RoleAssigners do
  @moduledoc """
  Whether anybody in a tenant can assign roles: the question behind the rule that a tenant
  keeps at least one person who can
  (`AshEnterprise.Security.Changes.KeepsSomeoneWhoAssignsRoles`).

  A person counts when all of these hold:

    * their account is active, and the business unit they are in is a live one of the tenant;
    * they hold a role there, directly or through a live team, by an assignment in force;
    * that role is live, and it grants `create` on `AshEnterprise.Security.UserRole` at
      `:global`, which is what `AshEnterprise.Security.UserRole.assign` needs.

  An automation principal does not count: it holds no person's role and cannot assign one.
  """

  alias AshEnterprise.Accounts.BusinessUnit
  alias AshEnterprise.Security.{TeamRole, UserRole}

  require Ash.Query

  @assigns inspect(UserRole)

  @doc """
  Who is there: `:open_ended` when somebody's assignment has no end, `:until` when every one
  of them ends on a date, `:nobody` when there is none. Reads without authorization, on a
  write's own path; never call it from a policy check.
  """
  @spec standing(Ash.UUID.t()) :: :open_ended | :until | :nobody
  def standing(tenant) do
    ends = ends(people(tenant), tenant) ++ ends(teams(tenant), tenant)

    cond do
      ends == [] -> :nobody
      Enum.any?(ends, &is_nil/1) -> :open_ended
      true -> :until
    end
  end

  defp people(tenant) do
    Ash.Query.filter(
      UserRole,
      exists(
        user,
        lifecycle_status == :active and
          exists(
            BusinessUnit,
            id == parent(owning_business_unit_id) and is_nil(archived_at) and
              organization_id == ^tenant
          )
      )
    )
  end

  defp teams(tenant) do
    Ash.Query.filter(
      TeamRole,
      exists(
        team,
        is_nil(archived_at) and
          exists(
            team_memberships,
            is_nil(archived_at) and
              exists(
                user,
                lifecycle_status == :active and
                  exists(
                    BusinessUnit,
                    id == parent(owning_business_unit_id) and is_nil(archived_at) and
                      organization_id == ^tenant
                  )
              )
          )
      )
    )
  end

  # The distinct ends of the assignments in `query` that are in force and reach the right to
  # assign.
  defp ends(query, tenant) do
    query
    |> Ash.Query.filter(
      (is_nil(valid_until) or valid_until > ^DateTime.utc_now()) and
        exists(
          role,
          is_nil(archived_at) and
            exists(
              role_privileges,
              is_nil(archived_at) and depth == :global and
                privilege.resource_name == ^@assigns and privilege.access_right == :create
            )
        )
    )
    |> Ash.Query.select([:valid_until])
    |> Ash.read!(authorize?: false, tenant: tenant)
    |> Enum.map(& &1.valid_until)
    |> Enum.uniq()
  end
end
