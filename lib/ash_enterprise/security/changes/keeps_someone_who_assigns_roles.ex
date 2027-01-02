defmodule AshEnterprise.Security.Changes.KeepsSomeoneWhoAssignsRoles do
  @moduledoc """
  A tenant keeps at least one person who can assign roles: a write that would leave it with
  none is refused, because nobody in the tenant could undo it.

  One rule for every act that can take the right away, and none of them is modelled: the
  question (`AshEnterprise.Security.RoleAssigners.standing/1`) is asked before the write and
  again after it, in the write's transaction, and the write is refused when the answer got
  worse. It is on:

    * a role's delete, and a role privilege's;
    * a role assignment's delete and its end, for a person and for a team, and the same
      assignment made again, which can bring an end with it;
    * a team's delete and a membership's;
    * a person's deactivation and their move to another business unit;
    * a business unit's delete, since a person in a deleted one is in no tenant.

  A bulk write asks for each of its rows once all of them are written.

  ## Worse, not wrong

  A tenant that has nobody already is not refused anything: no write there makes it worse. An
  assignment with an end counts for less than one without. So the last open-ended one cannot
  be given an end, or removed while only ending ones remain, and a tenant whose only
  assignments end may still change them as long as one is left.

  ## Two at once

  The tenant's audit lock (`AshEnterprise.Audit.LockOrder`), which every audited write takes
  anyway, is taken before the first question. Of two administrators who remove each other, the
  second asks once the first has committed, and is refused. An account write names no tenant,
  so `AshEnterprise.Accounts.Changes.TenantLockFirst` has taken the lock already.

  ## Who is not asked

  The privileged system actors (seeds, migrations, a tenant's erasure) and server code that
  runs with no actor. An automation principal, or someone acting for a person, is asked as the
  person is.

  ## Why it is a change and not a validation or a policy

  It has to see what the write did, so it needs both sides of it, and a validation has one. It
  reads, which a policy check may not.
  """

  use Ash.Resource.Change
  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Ash.Query

  alias AshEnterprise.Accounts.{BusinessUnit, User}
  alias AshEnterprise.Audit.LockOrder
  alias AshEnterprise.Security.RoleAssigners
  alias AshPlatform.SystemActor

  @rank %{nobody: 0, until: 1, open_ended: 2}

  @impl true
  def change(changeset, _opts, %{actor: actor}) do
    if asked?(actor), do: keep(changeset), else: changeset
  end

  # Both questions are asked around the write, which an atomic one has no place for.
  @impl true
  def atomic(_changeset, _opts, _context),
    do: {:not_atomic, "asks who can assign roles before and after the write"}

  defp asked?(nil), do: false
  defp asked?(%SystemActor{} = actor), do: not SystemActor.privileged?(actor)
  defp asked?(_person), do: true

  # Hooks on both sides rather than one around: a bulk write runs no `around_action`.
  defp keep(changeset) do
    changeset
    |> Ash.Changeset.before_action(fn changeset ->
      case tenant(changeset) do
        nil ->
          changeset

        tenant ->
          :ok = LockOrder.audit_lock!(tenant)
          before = {tenant, RoleAssigners.standing(tenant)}
          Ash.Changeset.put_context(changeset, :role_assigners_before, before)
      end
    end)
    |> Ash.Changeset.after_action(fn changeset, record ->
      with {tenant, before} <- changeset.context[:role_assigners_before],
           true <- @rank[RoleAssigners.standing(tenant)] < @rank[before] do
        {:error, refusal()}
      else
        _nobody_lost -> {:ok, record}
      end
    end)
  end

  # A person is in the tenant of their business unit: `User` carries none of its own.
  defp tenant(%{resource: User, data: %{owning_business_unit_id: nil}}), do: nil

  defp tenant(%{resource: User, data: %{owning_business_unit_id: unit_id}}) do
    BusinessUnit
    |> Ash.Query.filter(id == ^unit_id)
    |> Ash.Query.select([:organization_id])
    |> Ash.read_one!(authorize?: false)
    |> case do
      nil -> nil
      unit -> unit.organization_id
    end
  end

  defp tenant(changeset), do: changeset.tenant || Map.get(changeset.data, :organization_id)

  defp refusal do
    Ash.Error.Changes.InvalidChanges.exception(
      message:
        dgettext_noop(
          "errors",
          "An organization keeps at least one person who can assign roles. Give another active person a role that can assign roles, with no end date, then try again."
        )
    )
  end
end
