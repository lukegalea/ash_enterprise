defmodule AshEnterprise.Promotion.Changes.RunPurgeSweep do
  @moduledoc """
  Runs the slot's machinery purge sweep now: `AshPromotion.Sweeps.Purge.run/1`
  on this slot, the same entry the scheduled sweep calls. The sweep is
  machinery and its `:purge` act runs with authorization off, as the package's
  own sweeps do; every refusal is the sweep's telemetry and a warning, not an
  error. The act reports the slot as it was when it started — the sweep's
  writes are on the stored row (re-read to see them).
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _ctx) do
    Ash.Changeset.after_action(changeset, fn _changeset, slot ->
      {:ok, _outcome} = AshPromotion.Sweeps.Purge.run(slot)
      {:ok, slot}
    end)
  end
end
