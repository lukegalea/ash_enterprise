defmodule AshEnterprise.Promotion.Changes.RunPurgeSweep do
  @moduledoc """
  Runs the slot's machinery purge now, for the person who asked:
  `AshPromotion.Sweeps.Purge.run/1` on this slot, the same entry the scheduled sweep
  calls, with the mark that lets it release something
  (`AshEnterprise.Promotion.Validations.PurgeIsAskedFor`). The sweep is machinery and
  its `:purge` act runs with authorization off, as the package's own sweeps do.

  For the sweep a refusal is telemetry and a warning, and it tries again. The person is not
  there for the next tick, so for them it is an error that says so
  (`AshEnterprise.Promotion.Refused`): while something still uses what the slot served
  before, nothing is released and they ask again. The telemetry and the warning stay.

  The scheduled sweep does not run this change (`AshPromotion.Changes.Sweep` is its own).
  The act reports the slot as it was when it started: the sweep's writes are on the stored
  row (re-read to see them).
  """

  use Ash.Resource.Change

  alias AshEnterprise.Promotion.Refused
  alias AshEnterprise.Promotion.Validations.PurgeIsAskedFor

  @impl true
  def change(changeset, _opts, _ctx) do
    Ash.Changeset.after_action(changeset, fn _changeset, slot ->
      case AshPromotion.Sweeps.Purge.run(PurgeIsAskedFor.for_person(slot)) do
        {:ok, {:purged, _purged}} -> {:ok, slot}
        {:ok, {:refused, reason}} -> {:error, Refused.for(reason, :purge_now)}
        {:ok, :nothing_retired} -> {:error, nothing_kept()}
      end
    end)
  end

  defp nothing_kept, do: Refused.for({:unexpected_status, :slot, :no_retired}, :purge_now)
end
