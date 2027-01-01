defmodule AshEnterprise.Promotion.Changes.KeepSweepWrites do
  @moduledoc """
  Lets a scheduled sweep's own writes be the last word on the slot.

  The package runs a sweep in a `before_action` of an update of the slot, and the sweep writes
  the same slot through its own acts (`:record_reading`, `:purge`, `:demote_by_guard`). Every
  update here carries the platform's version lock, so the update around the sweep, still holding
  the version it started from, matched no row. It failed as stale and took the sweep's writes
  with it.

  That outer update accepts nothing and has nothing to write. This hook runs after the sweep's
  and gives the slot as the sweep left it as the action's result, so Ash writes nothing more.
  The acts inside are audited as themselves, and a sweep that changed nothing leaves no event.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      swept = Ash.get!(changeset.resource, changeset.data.id, authorize?: false)
      Ash.Changeset.set_result(changeset, {:ok, swept})
    end)
  end
end
