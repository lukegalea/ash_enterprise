defmodule AshEnterprise.Accounts.Changes.TenantLockFirst do
  @moduledoc """
  On a user's `:deactivate`, `:activate` and `:assign_to_business_unit`: takes the audit lock
  of each organization the write concerns before anything else, the one the person is in and
  the one they move to.

  `User` is in no tenant, so an account write that names none records its own event under the
  log's no-tenant lock. These three also read or write in the organization
  (`AshEnterprise.Security.Changes.KeepsSomeoneWhoAssignsRoles`,
  `AshEnterprise.Compliance.Changes.EnterPolicyScope`), under its lock. Two account writes that
  took the two locks in different orders would wait for each other, and Postgres would end one
  of them, so the organization's always comes first (`AshEnterprise.Audit.LockOrder`), and two
  organizations' come in the order of their ids.

  The organizations are read from the record as it was loaded, and need not be read again under
  the lock: `User` checks `version_number`, so a write on a record that has changed since is
  refused as stale.

  Declare it before any change that takes one of these locks.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias AshEnterprise.Accounts.BusinessUnit
  alias AshEnterprise.Audit.LockOrder

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      Enum.each(organizations(changeset), &LockOrder.audit_lock!/1)
      changeset
    end)
  end

  # The write itself takes the no-tenant lock, so these have to be held before it.
  @impl true
  def atomic(_changeset, _opts, _context),
    do: {:not_atomic, "takes locks in order before the write"}

  defp organizations(changeset) do
    [
      changeset.data.owning_business_unit_id,
      Ash.Changeset.get_attribute(changeset, :owning_business_unit_id)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> organizations_of()
  end

  defp organizations_of([]), do: []

  defp organizations_of(unit_ids) do
    BusinessUnit
    |> Ash.Query.filter(id in ^unit_ids)
    |> Ash.Query.select([:organization_id])
    |> Ash.read!(authorize?: false)
    |> Enum.map(& &1.organization_id)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort()
  end
end
