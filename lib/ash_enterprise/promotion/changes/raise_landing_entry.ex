defmodule AshEnterprise.Promotion.Changes.RaiseLandingEntry do
  @moduledoc """
  On a DMN gate table's promote (or rollback), raises the Attention entry the
  person acts on next: the confirmed table's digest and
  `priv/decisions/agent_gate_rules.dmn` for the landing PR to cut.

  Activation for the `agent.gate` slot stays the existing landing — the file
  changes only through its PR and the daemon loads it at boot — so promote
  never edits the file. The entry is written after the slot act commits; a
  failed entry write is logged by `AgentGate.raise_entry/1` and never undoes
  the promotion it describes.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Promotion.{AgentGate, Candidate}

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, slot ->
      if slot.key == AgentGate.slot_key() do
        raise_for_slot(changeset, slot)
      end

      {:ok, slot}
    end)
  end

  defp raise_for_slot(changeset, slot) do
    kind = if changeset.action.name == :rollback, do: :rollback, else: :landing

    with candidate_id when not is_nil(candidate_id) <- slot.current_candidate_id,
         {:ok, %Candidate{} = candidate} <- Ash.get(Candidate, candidate_id, authorize?: false),
         %{"type" => "decision"} <- candidate.artifact || %{} do
      _ = AgentGate.raise_landing(slot, candidate, kind)
      :ok
    else
      _other -> :ok
    end
  end
end
