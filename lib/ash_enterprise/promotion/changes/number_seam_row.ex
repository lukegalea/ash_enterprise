defmodule AshEnterprise.Promotion.Changes.NumberSeamRow do
  @moduledoc """
  Gives a seam row the next position in its slot and epoch, from the rows already stored.

  Both writers of the journal pass through it: the gate's outcomes
  (`AshEnterprise.Promotion.AgentGate.record_outcome/1`) and the package's own ask path, which
  numbers its rows from `AshPromotion.Counters`, a table in memory that starts at 1 again with
  every restart. Whatever number a caller brings is replaced.

  ## One writer at a time, in the audit log's order

  The slot's journal lock is taken before the highest position is read and held until the
  transaction ends, so the next writer reads this row committed. It is declared on the
  resource, after the base's changes, so the audit lock of the row's own event is already held
  (`AshEnterprise.Audit.Changes.AuditLockBeforeCreate`): every writer takes the two in one
  order, and nothing else takes this one.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias AshEnterprise.Repo.AdvisoryLock

  @impl true
  def change(changeset, _opts, _context) do
    # A place for the number, so that an ask with none of its own is not refused for it.
    changeset
    |> Ash.Changeset.force_change_attribute(:seq, 0)
    |> Ash.Changeset.before_action(fn changeset ->
      slot_id = Ash.Changeset.get_attribute(changeset, :slot_id)
      epoch = Ash.Changeset.get_attribute(changeset, :epoch)

      :ok = AdvisoryLock.xact_lock!("promotion_seam_rows", slot_id)
      Ash.Changeset.force_change_attribute(changeset, :seq, last(changeset, slot_id, epoch) + 1)
    end)
  end

  defp last(changeset, slot_id, epoch) do
    changeset.resource
    |> Ash.Query.filter(slot_id == ^slot_id and epoch == ^epoch)
    |> Ash.Query.sort(seq: :desc)
    |> Ash.Query.limit(1)
    |> Ash.Query.select([:seq])
    |> Ash.read_one!(authorize?: false)
    |> case do
      nil -> 0
      %{seq: seq} -> seq
    end
  end
end
