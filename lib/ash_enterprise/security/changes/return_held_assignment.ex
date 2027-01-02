defmodule AshEnterprise.Security.Changes.ReturnHeldAssignment do
  @moduledoc """
  Makes an assignment what the call says it is: one in force is returned as it is, and one
  that is not is put in force.

  For the upserts that give a person authority: `UserRole.assign` and `assign_governed`,
  `TeamRole.assign` and `TeamMembership.create`. The row is found by the action's own
  `upsert_identity`.

  ## In force: nothing is written

  Assigning a role someone already holds, in the same scope, returns the assignment in force
  and writes nothing: no row, no audit event. The upsert alone keeps a repeat to one row, but
  the audit wrapper records every create that reaches the data layer, and a recipe watching
  role assignments would start a review for an assignment nobody changed. An agent or a
  directory sync re-asserting a role does exactly that. So the row becomes the action's
  result (`Ash.Changeset.set_result/2`), which skips the data layer. A call that changes
  something the assignment carries (a different `valid_until`) is a change, and still runs
  the upsert and is recorded.

  ## Not in force: the same row, in force again

  Assigning a role again after its assignment ended puts it in force again. An upsert writes
  only what the call names, so a call that names no end writes that there is none. A revoked
  assignment is archived; the action sets `archived_at` itself where the identity covers
  archived rows. The write is the action's own, a create with every validation, stamp and
  review a first assignment has, and the earlier events keep the period before it.

  ## Who the row names

  `created_by_id` and `created_on` say who put the assignment in force, and when: an
  assignment in force again carries them anew, as a first assignment does, and nobody as
  `modified_by_id`. Somebody who changes the end of one in force is its `modified_by_id`,
  and the other two stay. The system has no id (`AshPlatform.Changes.StampProvenance`), so
  the column is then empty, rather than left naming an earlier person.

  The lookup runs in a `before_action`, after the action's policies admitted the caller, so
  a caller learns nothing they could not have learnt by assigning. It reads without
  authorization in the call's tenant, as `DefaultScopingBusinessUnit` reads the user: this is
  the action's own write path, not a policy check. It takes the tenant's audit lock first,
  which the write's audit event takes anyway (`AshEnterprise.Audit.LockOrder`), so of two
  calls at once the second sees what the first wrote.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias AshEnterprise.Audit.LockOrder

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      :ok = LockOrder.audit_lock!(changeset.tenant)

      case held(changeset) do
        nil -> put_in_force(changeset)
        assignment -> held_result(changeset, assignment)
      end
    end)
  end

  defp held_result(changeset, assignment) do
    if same_terms?(changeset, assignment),
      do: Ash.Changeset.set_result(changeset, {:ok, assignment}),
      else: stamp_changed(changeset, assignment)
  end

  # The only term an assignment carries beyond its key is when it ends; a membership has none.
  defp same_terms?(changeset, assignment) do
    not names_end?(changeset) or
      same_instant?(Ash.Changeset.get_attribute(changeset, :valid_until), assignment.valid_until)
  end

  defp same_instant?(%DateTime{} = a, %DateTime{} = b), do: DateTime.compare(a, b) == :eq
  defp same_instant?(a, b), do: a == b

  defp put_in_force(changeset) do
    changeset =
      if ends?(changeset.resource) and not names_end?(changeset),
        do: Ash.Changeset.force_change_attribute(changeset, :valid_until, nil),
        else: changeset

    # `StampProvenance` writes only a value, so a column it left alone is emptied here.
    # An upsert would otherwise keep what the row had.
    {by, on_behalf_by} = stamped(changeset)

    Ash.Changeset.force_change_attributes(changeset,
      created_by_id: by,
      created_on_behalf_by_id: on_behalf_by,
      created_on: DateTime.utc_now(),
      modified_by_id: nil,
      modified_on_behalf_by_id: nil
    )
  end

  # An upsert is a create, so the caller was stamped as the creator; here they changed it.
  defp stamp_changed(changeset, assignment) do
    {by, on_behalf_by} = stamped(changeset)

    Ash.Changeset.force_change_attributes(changeset,
      created_by_id: assignment.created_by_id,
      created_on_behalf_by_id: assignment.created_on_behalf_by_id,
      modified_by_id: by,
      modified_on_behalf_by_id: on_behalf_by
    )
  end

  defp stamped(changeset) do
    {Ash.Changeset.get_attribute(changeset, :created_by_id),
     Ash.Changeset.get_attribute(changeset, :created_on_behalf_by_id)}
  end

  defp names_end?(changeset), do: Ash.Changeset.changing_attribute?(changeset, :valid_until)

  defp ends?(resource), do: not is_nil(Ash.Resource.Info.attribute(resource, :valid_until))

  # The live row under the action's upsert identity, when it is in force.
  defp held(%{resource: resource} = changeset) do
    %{keys: keys} = Ash.Resource.Info.identity(resource, changeset.action.upsert_identity)
    key = Map.new(keys, &{&1, Ash.Changeset.get_attribute(changeset, &1)})

    if key |> Map.values() |> Enum.any?(&is_nil/1) do
      nil
    else
      resource
      |> Ash.Query.filter_input(key)
      |> in_force(ends?(resource))
      |> Ash.read_one!(authorize?: false, tenant: changeset.tenant)
    end
  end

  defp in_force(query, false), do: query

  defp in_force(query, true),
    do: Ash.Query.filter(query, is_nil(valid_until) or valid_until > ^DateTime.utc_now())
end
