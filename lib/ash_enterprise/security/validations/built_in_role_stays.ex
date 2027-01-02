defmodule AshEnterprise.Security.Validations.BuiltInRoleStays do
  @moduledoc """
  Built-in roles cannot be deleted: the Administrator role, which approvals find by its name
  (`AshEnterprise.Execution.Approval.role_name/1`), the Platform Operator role, every starter
  role of this build (`AshEnterprise.Platform.StarterRoles.all/0`), and any role marked
  `is_system_generated`.

  A built-in role is known by its name. The seeder, which makes them, does not mark the rows,
  and every tenant seeded so far has them unmarked. A role a tenant names like a built-in one
  is taken for it.

  Who should not have the role is taken off it instead. The privileged system actors and
  server code that runs with no actor may delete one (a tenant's erasure, a migration).
  """

  use Ash.Resource.Validation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Execution.Approval
  alias AshEnterprise.Platform.StarterRoles
  alias AshPlatform.SystemActor

  @operator "Platform Operator"

  @doc "Whether `role` is a built-in one."
  @spec built_in?(Ash.Resource.record()) :: boolean()
  def built_in?(role), do: role.is_system_generated or role.name in names()

  @impl true
  def validate(changeset, _opts, %{actor: actor}) do
    if not exempt?(actor) and built_in?(changeset.data),
      do: {:error, Ash.Error.Changes.InvalidChanges.exception(message: message())},
      else: :ok
  end

  defp exempt?(nil), do: true
  defp exempt?(%SystemActor{} = actor), do: SystemActor.privileged?(actor)
  defp exempt?(_person), do: false

  defp names,
    do: [Approval.role_name(:administrator), @operator | Enum.map(StarterRoles.all(), & &1.name)]

  defp message do
    dgettext_noop(
      "errors",
      "Built-in roles cannot be deleted. Take the role away from the people and teams that hold it instead."
    )
  end
end
