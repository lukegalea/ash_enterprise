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

  import AshEnterprise.Test.DailyFixtures, only: [member!: 3, tenant!: 1]
  import ExUnit.CaptureLog

  require Ash.Query

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Promotion.{Candidate, SeamRow, Slot}
  alias AshEnterprise.Test.PromotionSlots
  alias AshPromotion.Error, as: Refusal
  alias AshPromotion.Slot.AshOban.{Scheduler, Worker}
  alias AshPromotion.Sweeps

  @queue :ash_promotion_sweeps

  setup do
    PromotionSlots.switched!(%{
      journal: %{"record" => true, "sample" => 1.0, "max_rows" => 2}
    })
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

    swept = PromotionSlots.reload(slot)
    assert %{"asks" => 1, "unknown_share" => +0.0} = swept.reading
    assert {swept.current_candidate_id, swept.epoch} == {current.id, 1}
    assert swept.retired_candidate_id == retired.id
  end

  test "sweep_reading swaps back on a breached guard",
       %{slot: slot, current: current, retired: retired} do
    slot = Ash.Seed.update!(slot, %{guard: %{"max_unknown_share" => 0.5, "window" => 10}})
    seam_row!(slot, current, 1, "unknown")

    assert %{success: 1, failure: 0} = sweep!(Scheduler.SweepReading, Worker.SweepReading, slot)

    swept = PromotionSlots.reload(slot)
    assert swept.reading["demoted_by"] == "guard"
    assert {swept.current_candidate_id, swept.epoch} == {retired.id, 2}
    assert swept.retired_candidate_id == current.id
    assert {status(retired), status(current)} == {:active, :retired}
  end

  test "sweep_purge releases nothing, however long ago the switch was",
       %{slot: slot, retired: retired} do
    long_ago = ~U[2020-01-01 00:00:00.000000Z]
    past = %{inserted_at: long_ago, updated_at: long_ago}
    Ash.Seed.update!(retired, Map.put(past, :promoted_at, long_ago))

    slot =
      Ash.Seed.update!(
        slot,
        Map.put(past, :guard, %{"max_unknown_share" => 0.0, "window" => 1})
      )

    log =
      capture_log(fn ->
        assert %{success: 1, failure: 0} = sweep!(Scheduler.SweepPurge, Worker.SweepPurge, slot)
      end)

    assert log =~ "kept_until_a_person_purges"
    assert PromotionSlots.reload(slot).retired_candidate_id == retired.id
    assert status(retired) == :retired

    # Nor does the package's sweep of every slot, or the machinery's own purge.
    capture_log(fn -> Sweeps.Purge.run_all() end)

    assert {:error, error} = Ash.update(slot, %{}, action: :purge, actor: SystemActor.oban())
    assert {:error, :kept_until_a_person_purges} = Refusal.from({:error, error})
    assert status(retired) == :retired
  end

  test "the platform operator purges after the sweep has left it",
       %{slot: slot, retired: retired} do
    capture_log(fn -> sweep!(Scheduler.SweepPurge, Worker.SweepPurge, slot) end)
    operator = tenant!(operator?: true)

    assert {:ok, _slot} =
             slot
             |> PromotionSlots.reload()
             |> Ash.update(%{},
               action: :purge_now,
               actor: operator.actor,
               tenant: operator.tenant
             )

    assert PromotionSlots.reload(slot).retired_candidate_id == nil
    assert status(retired) == :released

    # Nothing is retired now, so the next tick has no job for this slot.
    assert :ok = perform_job(Scheduler.SweepPurge, %{})
    assert all_enqueued(worker: Worker.SweepPurge) == []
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

  test "the scheduled sweeps run as the scheduler", %{slot: slot} do
    marked = [context: %{private: %{ash_oban?: true}}]
    admin = tenant!(operator?: true)
    member = member!(admin, "Slots", for(right <- [:read, :write], do: {Slot, right, :global}))
    people = for person <- [admin, member], do: [actor: person.actor, tenant: person.tenant]

    for sweep <- [:sweep_reading, :sweep_purge, :sweep_trim] do
      assert may?(slot, sweep, marked)
      assert may?(slot, sweep, actor: SystemActor.oban())
      refute may?(slot, sweep, [])
      refute may?(slot, sweep, actor: SystemActor.process())

      for person <- people do
        refute may?(slot, sweep, person)
        refute may?(slot, sweep, person ++ marked)
      end
    end

    for act <- [:purge, :rollback, :purge_now], do: refute(may?(slot, act, marked))

    assert Ash.read!(Slot, actor: nil) == []
  end

  defp may?(slot, action, opts),
    do: Ash.can?(Ash.Changeset.for_update(slot, action, %{}, opts), opts[:actor])

  # A cron tick: the scheduler's own `perform/1`, then the queue.
  defp sweep!(scheduler, worker, slot) do
    assert :ok = perform_job(scheduler, %{})
    assert [%{args: %{"primary_key" => %{"id" => id}}}] = all_enqueued(worker: worker)
    assert id == slot.id

    Oban.drain_queue(queue: @queue)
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

  defp status(candidate), do: Ash.get!(Candidate, candidate.id, authorize?: false).status
end
