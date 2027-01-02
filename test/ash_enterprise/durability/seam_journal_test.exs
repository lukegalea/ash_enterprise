defmodule AshEnterprise.Durability.SeamJournalTest do
  @moduledoc """
  The `agent.gate` seam journal written from several connections at once (ADR 0102): the first
  calls ever open the slot once, every outcome gets a position of its own, and a recorder
  meeting a person's act on the slot takes the locks in the same order.

  SYNTHETIC data only.
  """

  # Serial: the agent.gate slot is one row of the durability database, which is not sandboxed,
  # and these tests truncate it.
  use AshEnterprise.DurabilityCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, tenant!: 1]

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Promotion.{AgentGate, Candidate, SeamRow, Slot}
  alias AshEnterprise.SystemOne.GateCallOutcome

  require Ash.Query

  setup do
    # The slot is one row for the whole database, and these tests are about its first use.
    Repo.query!("TRUNCATE promotion_slots CASCADE")
    AshPromotion.Pointer.drop(AgentGate.slot_key())
    on_exit(fn -> AshPromotion.Pointer.drop(AgentGate.slot_key()) end)
    :ok
  end

  test "the first calls, all at once: one slot, and each outcome with its own position" do
    tenants = for _ <- 1..4, do: tenant!().tenant

    outcomes = race(8, fn index -> record!(Enum.at(tenants, rem(index, 4))) end)

    assert [slot] = Ash.read!(Slot, authorize?: false)
    assert [%{id: seated}] = Ash.read!(Candidate, authorize?: false)
    assert slot.current_candidate_id == seated

    rows = rows(slot)
    assert Enum.map(rows, & &1.seq) == Enum.to_list(1..8)
    assert Enum.sort(Enum.map(rows, & &1.request_id)) == Enum.sort(Enum.map(outcomes, & &1.id))
  end

  test "an outcome recorded while a person rolls the slot back: both stand" do
    admin = tenant!(operator?: true)
    slot = retired_beside_current!(AgentGate.ensure!())

    record = fn -> record!(admin.tenant) end

    rollback = fn ->
      Ash.update(slot, %{}, action: :rollback, actor: admin.actor, tenant: admin.tenant)
    end

    assert {%GateCallOutcome{id: id}, {:ok, %{epoch: 2}}} =
             in_turn(admin.tenant, record, rollback)

    assert [%{request_id: ^id, epoch: 1, seq: 1}] = rows(slot)
  end

  defp retired_beside_current!(slot) do
    retired =
      Candidate
      |> Ash.get!(slot.current_candidate_id, authorize?: false)
      |> Ash.Seed.update!(%{status: :retired})

    current =
      Candidate
      |> Ash.create!(
        %{
          slot_id: slot.id,
          kind: :rule,
          artifact: retired.artifact,
          claim: :equivalent,
          decoder: retired.decoder,
          decoder_opts: retired.decoder_opts,
          proposal: %{"resource" => "SYNTHETIC", "id" => Ash.UUID.generate()}
        },
        action: :propose,
        authorize?: false
      )
      |> Ash.Seed.update!(%{status: :active})

    Ash.Seed.update!(slot, %{
      epoch: 1,
      current_candidate_id: current.id,
      retired_candidate_id: retired.id
    })
  end

  defp record!(tenant) do
    n = System.unique_integer([:positive])

    Ash.create!(
      GateCallOutcome,
      %{
        request_digest: "sha256:synthetic-#{n}",
        tool: "edit",
        command_input: "",
        path: "AGENTS.md",
        repo_kind: :first_party,
        session_ref: "session-#{n}",
        table_decision: :ask,
        rule_id: "ae_agents_md",
        settled: :approved,
        run_digest: "manual",
        recorded_by: "test"
      },
      action: :record,
      actor: SystemActor.process(),
      tenant: tenant
    )
  end

  defp rows(slot) do
    SeamRow
    |> Ash.Query.filter(slot_id == ^slot.id)
    |> Ash.Query.sort(epoch: :asc, seq: :asc)
    |> Ash.read!(authorize?: false)
  end
end
