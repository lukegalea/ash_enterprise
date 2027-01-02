defmodule AshEnterprise.Bpmn.Actions.ReleaseClaim do
  @moduledoc """
  `HumanTask.release_claim`: frees a task from a holder who no longer qualifies for it, so
  another of its candidates can claim it. The holder can neither complete it nor delegate it
  (`AshEnterprise.Process.CandidateStanding`).

  The task is read as the person through `HumanTask.to_release`, which holds the rule of who may
  free which claim (`AshEnterprise.Bpmn.Preparations.ReleasableClaims`), after the tenant's audit
  lock and in the release's own transaction: a role given back to the holder, or a delegation,
  happens before the question or after the release. `AshBpmn.release_task/2` opens the task again
  and records who held it, who freed it and why, as a `:task_released` event of the task. The
  people the task's clauses name today are then its candidates too
  (`AshEnterprise.Process.CandidateRenewal`), so somebody given the role since can claim it.
  """

  use Ash.Resource.Actions.Implementation

  require Logger

  alias AshEnterprise.Audit.LockOrder
  alias AshEnterprise.Bpmn.{HumanTask, Outcomes}
  alias AshEnterprise.Process.CandidateRenewal

  @impl true
  def run(input, _opts, context) do
    opts = Ash.Context.to_opts(context)
    %{record_id: id, reason: reason} = input.arguments
    :ok = LockOrder.audit_lock!(context.tenant)

    with {:ok, task} <- releasable(id, opts),
         {:ok, released} <-
           AshBpmn.release_task(task,
             reason: reason,
             actor: context.actor,
             tenant: task.organization_id
           ),
         :ok <- renew(released, context.actor) do
      {:ok, "Freed — #{task.name}."}
    else
      {:error, error} -> {:error, Outcomes.refusal(error, :record_id)}
    end
  end

  # Who the clauses name today could not be read: nothing is freed, and the person is told to try
  # again. The error is the engine's, whose text names no record.
  defp renew(task, actor) do
    CandidateRenewal.renew(task)
    :ok
  rescue
    error ->
      Logger.warning("release of task #{task.id}: not renewed: #{inspect(error.__struct__)}")
      person = %{type: :user, id: actor.id}
      {:error, %AshBpmn.CandidateUnchecked{principal: person, task_id: task.id, reason: error}}
  end

  defp releasable(id, opts) do
    HumanTask
    |> Ash.Query.for_read(:to_release, %{task_id: id}, opts)
    |> Ash.read_one()
    |> case do
      {:ok, %HumanTask{} = task} -> {:ok, task}
      {:ok, nil} -> {:error, "is not a claim you can free"}
      {:error, error} -> {:error, error}
    end
  end
end
