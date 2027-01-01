defmodule AshEnterprise.Promotion.Changes.ProposeGateCandidate do
  @moduledoc """
  Files a confirmed `AshEnterprise.SystemOne.GateProposal` as a candidate on
  the `agent.gate` slot (`AshEnterprise.Promotion.AgentGate.propose_candidate/3`).

  The person's confirm is both the proposal's disposition (ADR 0079: the
  person's check is the confirm) and the point the exact reviewed XML enters
  the slot's lifecycle as a `:rule` candidate linked back to that proposal
  row and its digest. Confirm is one action in one transaction: if the
  candidate cannot be filed the confirm rolls back, so a confirmed proposal
  always has its candidate. Idempotent per proposal.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, proposal ->
      slot = AshEnterprise.Promotion.AgentGate.ensure!()

      case AshEnterprise.Promotion.AgentGate.propose_candidate(slot, proposal, changeset.tenant) do
        {:error, reason} -> {:error, reason}
        _ok -> {:ok, proposal}
      end
    end)
  end
end
