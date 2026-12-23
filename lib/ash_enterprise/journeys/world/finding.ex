defmodule AshEnterprise.Journeys.World.Finding do
  @moduledoc """
  A compliance finding a journey can open by the id of its control: `{:finding,
  "kyc.sanctions"}` is what the demo KYC rule sets said about one synthetic customer
  under that control.

  Nothing here writes a finding. The rule sets are the demo program's own
  (`AshEnterprise.Compliance.Seeds`), the facts are recorded as a compliance officer's
  review (`AshEnterprise.Compliance.Kyc.record_review/4`, as the administrator), and the
  events are folded through `AshEnterprise.Compliance.Projector`, which evaluates them
  with `ash_rules`. The review is folded in this process
  (`AshCompliance.Testing.drain_sync/3`) rather than by the projector's server, so the
  finding is there before the journey's first step.

  The review says the sanctions screening did not clear, and says nothing about the
  identity check: one control is breached and another cannot be evaluated.
  """

  @behaviour AshEnterprise.Journeys.World.Record

  require Ash.Query

  alias AshCompliance.Resources.Finding
  alias AshEnterprise.Compliance.EventLog
  alias AshEnterprise.Compliance.Kyc
  alias AshEnterprise.Compliance.Projector
  alias AshEnterprise.Compliance.Seeds
  alias AshEnterprise.Security.ActorContext

  @subject "customer-1042"

  # What the officer's review found. There is no `identity_confirmed` fact.
  @facts [
    ["customer", "status", "active"],
    ["customer", "jurisdiction", "regulated"],
    ["customer", "email_domain", "example.com"],
    ["customer", "sanctions_cleared", false],
    ["customer", "risk_tier", "medium"],
    ["customer", "review_completed", true],
    ["customer", "mfa_enrolled", true],
    ["customer", "open_remedications", 0]
  ]

  # A fixed instant, so the finding's first and last seen are the same on every run.
  @reviewed_at ~U[2026-03-02 09:00:00Z]

  @impl true
  def prepare!(_context), do: :ok

  @impl true
  def seed!(control_id, context) do
    unless finding(control_id, context.tenant), do: review!(context)

    finding(control_id, context.tenant) ||
      raise "the KYC rule sets file no finding under control #{control_id}"
  end

  defp review!(%{tenant: tenant, admin: admin}) do
    {:ok, _bundle} = Seeds.seed(tenant)
    officer = ActorContext.attach(admin, ActorContext.build(admin, tenant: tenant))

    :ok =
      Kyc.record_review(tenant, @subject, @facts, actor: officer, occurred_at: @reviewed_at)

    events =
      EventLog
      |> Ash.Query.sort(id: :asc)
      |> Ash.read!(authorize?: false)
      |> Enum.filter(&(&1.metadata["organization_id"] == tenant))
      |> Enum.map(fn event ->
        Map.take(event, [:id, :occurred_at, :metadata, :resource, :action, :action_type])
      end)

    :ok = AshCompliance.Testing.drain_sync(Projector, events)
  end

  defp finding(control_id, tenant) do
    Finding
    |> Ash.Query.filter(
      organization_id == ^tenant and control_id == ^control_id and subject_id == ^@subject
    )
    |> Ash.read_one!(authorize?: false, tenant: tenant)
  end
end
