defmodule AshEnterprise.Promotion.SlotSweepsTest do
  @moduledoc """
  The slot's three scheduled sweeps the way production runs them: the scheduler `ash_oban`
  puts in the crontab reads the slots and enqueues a job for each, and the job's worker runs
  the sweep action. No actor and no tenant, with the slot's policies on. What is asserted is
  the stored row, with a retired candidate present: each sweep writes the slot from inside an
  update of the same slot, and every update here is version-locked. SYNTHETIC data only.
  """

  # Serial: the pointer of each slot is in :persistent_term.
  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import ExUnit.CaptureLog

  require Ash.Query

  alias AshEnterprise.Promotion.{Candidate, SeamRow, Slot}
  alias AshPromotion.Slot.AshOban.{Scheduler, Worker}

  @queue :ash_promotion_sweeps

  setup do
    slot =
      Ash.create!(
        Slot,
        %{
          key: "sweeps.slot.#{System.unique_integer([:positive])}",
          contract: %{"input" => %{}, "output" => "string"},
          journal: %{"record" => true, "sample" => 1.0, "max_rows" => 2}
        },
        action: :open,
        authorize?: false
      )

    on_exit(fn -> AshPromotion.Pointer.drop(slot.key) end)

    retired = candidate!(slot, :retired)
    current = candidate!(slot, :active)

    slot =
      Ash.Seed.update!(slot, %{
        epoch: 1,
        current_candidate_id: current.id,
        retired_candidate_id: retired.id
      })

    %{slot: slot, retired: retired, current: current}
  end

  test "the crontab has each sweep's scheduler, and a queue runs its jobs" do
    config =
      AshOban.config(
        Application.fetch_env!(:ash_enterprise, :ash_domains),
        Application.fetch_env!(:ash_enterprise, Oban)
      )

    {_cron, opts} = List.keyfind(config[:plugins], Oban.Plugins.Cron, 0)
    scheduled = Enum.map(opts[:crontab], &elem(&1, 1))

    for scheduler <- [Scheduler.SweepReading, Scheduler.SweepPurge, Scheduler.SweepTrim] do
      assert scheduler in scheduled
    end

    assert config[:queues][@queue]
  end

  test "sweep_reading stores the reading", %{slot: slot, current: current, retired: retired} do
    seam_row!(slot, current, 1, "answered")

    assert %{success: 1, failure: 0} = sweep!(Scheduler.SweepReading, Worker.SweepReading, slot)

    swept = reload(slot)
    assert %{"asks" => 1, "unknown_share" => +0.0} = swept.reading
    assert {swept.current_candidate_id, swept.epoch} == {current.id, 1}
    assert swept.retired_candidate_id == retired.id
  end

  test "sweep_reading swaps back on a breached guard",
       %{slot: slot, current: current, retired: retired} do
    slot = Ash.Seed.update!(slot, %{guard: %{"max_unknown_share" => 0.5, "window" => 10}})
    seam_row!(slot, current, 1, "unknown")

    assert %{success: 1, failure: 0} = sweep!(Scheduler.SweepReading, Worker.SweepReading, slot)

    swept = reload(slot)
    assert swept.reading["demoted_by"] == "guard"
    assert {swept.current_candidate_id, swept.epoch} == {retired.id, 2}
    assert swept.retired_candidate_id == current.id
    assert {status(retired), status(current)} == {:active, :retired}
  end

  test "sweep_purge releases the retired candidate", %{slot: slot, retired: retired} do
    assert %{success: 1, failure: 0} = sweep!(Scheduler.SweepPurge, Worker.SweepPurge, slot)

    assert reload(slot).retired_candidate_id == nil
    assert status(retired) == :released

    # Nothing is retired now, so the next tick has no job for this slot.
    assert :ok = perform_job(Scheduler.SweepPurge, %{})
    assert all_enqueued(worker: Worker.SweepPurge) == []
  end

  test "sweep_purge leaves a candidate that is in use, and the job succeeds",
       %{slot: slot, retired: retired} do
    AshPromotion.Counters.enter(retired.id)
    on_exit(fn -> AshPromotion.Counters.leave(retired.id) end)

    assert %{success: 1, failure: 0} = sweep!(Scheduler.SweepPurge, Worker.SweepPurge, slot)

    assert reload(slot).retired_candidate_id == retired.id
    assert status(retired) == :retired
  end

  test "sweep_trim leaves a journal within its cap", %{slot: slot, current: current} do
    for seq <- 1..2, do: seam_row!(slot, current, seq, "answered")

    assert %{success: 1, failure: 0} = sweep!(Scheduler.SweepTrim, Worker.SweepTrim, slot)
    assert positions(slot) == [1, 2]
  end

  # GAP: a trim of audited rows (issue 674, item 3). `AshPromotion.Sweeps.Trim` deletes with
  # `Ash.bulk_destroy/4` and its default strategy, `:atomic`. An audited action is never
  # atomic, so the delete is refused, the job is discarded and the journal keeps its rows.
  # The package has to pass `strategy: [:atomic, :atomic_batches, :stream]`; then the rows
  # left are 3 and 4, and this test says so by failing.
  test "sweep_trim cannot yet trim a journal beyond its cap, and loses nothing",
       %{slot: slot, current: current} do
    for seq <- 1..4, do: seam_row!(slot, current, seq, "answered")

    {result, log} =
      with_log(fn -> sweep!(Scheduler.SweepTrim, Worker.SweepTrim, slot) end)

    assert %{success: 0, discard: 1} = result
    assert log =~ "NoMatchingBulkStrategy"
    assert positions(slot) == [1, 2, 3, 4]
  end

  test "a call with no actor reaches the sweeps and their read only as ash_oban's own",
       %{slot: slot} do
    marked = [context: %{private: %{ash_oban?: true}}]

    for sweep <- [:sweep_reading, :sweep_purge, :sweep_trim] do
      assert Ash.can?(Ash.Changeset.for_update(slot, sweep, %{}, marked), nil)
      refute Ash.can?(Ash.Changeset.for_update(slot, sweep, %{}), nil)
    end

    for act <- [:purge, :rollback, :purge_now] do
      refute Ash.can?(Ash.Changeset.for_update(slot, act, %{}, marked), nil)
    end

    assert Ash.read!(Slot, actor: nil) == []
  end

  # A cron tick: the scheduler's own `perform/1`, then the queue.
  defp sweep!(scheduler, worker, slot) do
    assert :ok = perform_job(scheduler, %{})
    assert [%{args: %{"primary_key" => %{"id" => id}}}] = all_enqueued(worker: worker)
    assert id == slot.id

    Oban.drain_queue(queue: @queue)
  end

  defp candidate!(slot, status) do
    Candidate
    |> Ash.create!(
      %{
        slot_id: slot.id,
        kind: :rule,
        artifact: %{
          "type" => "rule_set",
          "key" => slot.key,
          "version" => 1,
          "content_hash" => "SYNTHETIC: #{status}",
          "locator" => %{}
        },
        claim: :equivalent,
        decoder: AshEnterprise.Test.PromotionDecoder,
        proposal: %{"resource" => "SYNTHETIC", "id" => Ash.UUID.generate()}
      },
      action: :propose,
      authorize?: false
    )
    |> Ash.Seed.update!(%{status: status})
  end

  defp seam_row!(slot, candidate, seq, status) do
    Ash.create!(
      SeamRow,
      %{
        slot_id: slot.id,
        candidate_id: candidate.id,
        epoch: slot.epoch,
        seq: seq,
        request_id: Ash.UUID.generate(),
        request: %{},
        result: %{"status" => status, "value" => nil}
      },
      action: :record,
      authorize?: false
    )
  end

  defp positions(slot) do
    SeamRow
    |> Ash.Query.filter(slot_id == ^slot.id)
    |> Ash.Query.sort(seq: :asc)
    |> Ash.read!(authorize?: false)
    |> Enum.map(& &1.seq)
  end

  defp reload(slot), do: Ash.get!(Slot, slot.id, authorize?: false)
  defp status(candidate), do: Ash.get!(Candidate, candidate.id, authorize?: false).status
end
