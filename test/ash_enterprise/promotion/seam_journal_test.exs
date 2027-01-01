defmodule AshEnterprise.Promotion.SeamJournalTest do
  @moduledoc """
  The `agent.gate` seam journal against its own failures (ADR 0102): a position comes from
  the rows already stored, so a restart loses nothing, and a journal write that fails for any
  reason leaves the outcome it describes standing.

  `AshEnterprise.Durability.SeamJournalTest` holds the same over several connections.
  SYNTHETIC data only.
  """

  # Serial: the agent.gate slot is one global row, and its pointer is in :persistent_term.
  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures
  import ExUnit.CaptureLog

  require Ash.Query

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Promotion.{AgentGate, SeamRow, Slot}
  alias AshEnterprise.SystemOne.GateCallOutcome

  @key "agent.gate"

  setup do
    AshPromotion.Pointer.drop(@key)
    on_exit(fn -> AshPromotion.Pointer.drop(@key) end)

    %{tenant: tenant!().tenant, slot: AgentGate.ensure!()}
  end

  test "after a restart resets the package's counter, every outcome is recorded and journaled",
       %{tenant: tenant, slot: slot} do
    before = for _ <- 1..2, do: record!(tenant)
    restart!(slot)
    later = for _ <- 1..2, do: record!(tenant)

    assert stored?(before ++ later, tenant)
    assert positions(slot) == Enum.with_index(before ++ later, &{&1.id, &2 + 1})
  end

  test "an ask and an outcome number their rows from one place", %{tenant: tenant, slot: slot} do
    first = record!(tenant)
    restart!(slot)

    request = %{"tool" => "edit", "command" => "", "path" => "AGENTS.md", "repo_kind" => nil}
    assert {:ok, %{request_id: asked}} = AshPromotion.ask(@key, request)
    last = record!(tenant)

    assert positions(slot) == [{first.id, 1}, {asked, 2}, {last.id, 3}]
  end

  test "a row the database refuses leaves the outcome and what follows it",
       %{tenant: tenant, slot: slot} do
    # No such candidate: the foreign key refuses the row and aborts the statement's transaction.
    Ash.Seed.update!(slot, %{current_candidate_id: Ash.UUID.generate()})

    {outcome, log} = with_log(fn -> record!(tenant) end)

    assert log =~ "agent.gate seam row"
    assert stored?([outcome], tenant)
    assert positions(slot) == []

    Ash.Seed.update!(Ash.get!(Slot, slot.id, authorize?: false), %{
      current_candidate_id: slot.current_candidate_id
    })

    next = record!(tenant)
    assert positions(slot) == [{next.id, 1}]
  end

  test "a row refused before it reaches the database leaves the transaction it was part of",
       %{tenant: tenant, slot: slot} do
    {{:ok, outcome}, log} =
      with_log(fn ->
        Repo.transaction(fn ->
          outcome = record!(tenant)
          assert AgentGate.record_outcome(%{outcome | id: "not an id"}) == :error
          outcome
        end)
      end)

    assert log =~ "agent.gate seam row"
    assert stored?([outcome], tenant)
    assert positions(slot) == [{outcome.id, 1}]
  end

  # What a restart does to `AshPromotion.Counters`: its table starts empty.
  defp restart!(slot) do
    :ok = AshPromotion.Counters.init()
    :ets.delete(AshPromotion.Counters, {:seq, slot.id, slot.epoch})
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

  defp stored?(outcomes, tenant) do
    ids = Enum.map(outcomes, & &1.id)

    GateCallOutcome
    |> Ash.Query.filter(id in ^ids)
    |> Ash.count!(tenant: tenant, authorize?: false) == length(ids)
  end

  defp positions(slot) do
    SeamRow
    |> Ash.Query.filter(slot_id == ^slot.id)
    |> Ash.Query.sort(epoch: :asc, seq: :asc)
    |> Ash.read!(authorize?: false)
    |> Enum.map(&{&1.request_id, &1.seq})
  end
end
