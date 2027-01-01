defmodule AshEnterprise.Promotion.Changes.RunPurgeSweep do
  @moduledoc """
  Runs the slot's machinery sweep act now, as the `oban` system actor: the same
  action the scheduled purge sweep runs, narrowed to this one slot. The sweep
  action is machinery (`:sweep_*` is in no `human_only`/`machinery_only` list), so
  the system-actor bypass reaches it with `authorize?` on.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Platform.SystemActor

  @impl true
  def change(changeset, _opts, _ctx) do
    Ash.Changeset.after_action(changeset, fn _changeset, slot ->
      case Ash.update(slot, %{}, action: :sweep_purge, actor: SystemActor.oban()) do
        :ok -> {:ok, slot}
        {:ok, _} = ok -> ok
        {:error, reason} -> {:error, reason}
      end
    end)
  end
end
