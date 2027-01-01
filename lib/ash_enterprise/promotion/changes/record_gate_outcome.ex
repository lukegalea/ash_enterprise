defmodule AshEnterprise.Promotion.Changes.RecordGateOutcome do
  @moduledoc """
  Copies each recorded `AshEnterprise.SystemOne.GateCallOutcome` into the
  `agent.gate` slot's seam journal (`AshEnterprise.Promotion.SeamRow`).

  It is an after-action hook on the outcome's `:record` create, not an
  `AshOban` trigger. In this host an AshOban trigger is a cron-driven sweep
  over rows matching `where`; the copy belongs in the outcome's own
  transaction so that neither commits without the other having been tried, and
  the test suite's SQL sandbox never executes Oban jobs. A seam row that fails
  is undone by itself and logged (`AgentGate.record_outcome/1`): losing a
  journal row must never undo the outcome it describes (the slot's own ask path
  makes the same choice).
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, outcome ->
      _ = AshEnterprise.Promotion.AgentGate.record_outcome(outcome)
      {:ok, outcome}
    end)
  end
end
