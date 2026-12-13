defmodule AshEnterprise.Durability.RunDelegationTest do
  @moduledoc """
  A run is cancelled while the child it started reports (`AshAgent.Delegation`, ADR 0056), on
  connections of their own. Each writes both runs' rows, the call that joins them and the
  tenant's audit chain, so one waits for the other and both finish: the child ends once,
  nothing of the budget stays held, and what it used is counted once.

  The child's model call is open when the two meet, and which of them gets the audit lock
  first is forced (`AshEnterprise.Durability.in_turn/3`).
  """

  use AshEnterprise.DurabilityCase, async: false

  # Each test publishes two agents under four eyes: a minute on a busy host is not enough.
  @moduletag timeout: 300_000

  import AshEnterprise.Test.Execution.Delegating
  import AshEnterprise.Test.Execution.Runs

  alias AshEnterprise.Execution

  setup do
    in_zone!()
    pause_queues!()
    clinic = clinic!()
    agents!(clinic)
    run = lead!(clinic.nurse)
    {call, child} = delegated!(run)
    %{clinic: clinic, run: run, call: call, child: child, step: reporting!(child)}
  end

  # The child's last step, with its model call open: it ends when told to.
  defp reporting!(child) do
    script!([{:text, "SYNTHETIC: noted"}, {:pause, ~s({"summary":), ~s("SYNTHETIC: noted"})}])
    flush_requests()
    :queued = step!(child)
    assert_receive {:model_request, _messages, _tools, _opts}, 10_000
    step = Task.async(fn -> step!(child) end)
    assert_receive {:model_request, _messages, _tools, _opts}, 10_000
    step
  end

  defp flush_requests do
    receive do
      {:model_request, _, _, _} -> flush_requests()
    after
      0 -> :ok
    end
  end

  # A cancellation that read the run before its child wrote it is refused as stale, and asked
  # again.
  defp cancel!(run, clinic, attempts \\ 5) do
    admin = [actor: clinic.admin.actor, tenant: clinic.tenant]

    case Execution.request_agent_run_cancel(run(run), admin) do
      {:ok, cancelled} -> cancelled
      {:error, _moved} when attempts > 1 -> cancel!(run, clinic, attempts - 1)
    end
  end

  defp announced(run) do
    id = run.id

    [query: [filter: [subject: id]], authorize?: false, tenant: run.organization_id]
    |> Execution.list_run_finished!()
    |> Enum.map(& &1.data["status"])
  end

  test "the cancellation first: the child is cancelled, and its report reaches nobody", ctx do
    finish = fn -> send(ctx.step.pid, :scripted_continue) end

    {cancelled, _sent} =
      in_turn(ctx.clinic.tenant, fn -> cancel!(ctx.run, ctx.clinic) end, finish)

    Task.await(ctx.step, 20_000)

    assert cancelled.status == :cancelled
    assert run(ctx.child).status == :cancelled
    refute call(ctx.call).status == :succeeded
    assert run(ctx.run).delegated["held"] == %{}
    assert run(ctx.run).budget_holds == %{}
    assert {announced(ctx.run), announced(ctx.child)} == {["cancelled"], ["cancelled"]}
  end

  test "the report first: the child is done and counted once, and the run is cancelled", ctx do
    before = run(ctx.run)
    finish = fn -> send(ctx.step.pid, :scripted_continue) end

    {_sent, cancelled} =
      in_turn(ctx.clinic.tenant, finish, fn -> cancel!(ctx.run, ctx.clinic) end)

    assert Task.await(ctx.step, 20_000) == :completed

    assert cancelled.status == :cancelled
    child = run(ctx.child)
    assert child.status == :completed
    assert call(ctx.call).status == :succeeded

    run = run(ctx.run)
    assert run.budget_spent == before.budget_spent + child.budget_spent
    assert run.delegated["held"] == %{}
    assert run.budget_holds == %{}
    assert {announced(run), announced(child)} == {["cancelled"], ["completed"]}
  end
end
