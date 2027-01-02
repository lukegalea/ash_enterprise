defmodule AshEnterprise.Bpmn.Actions.DecideTask do
  @moduledoc """
  `HumanTask.approve` / `HumanTask.reject`: decide one task the actor may
  act on, through the process engine (ADR 0015 — approvals live in Ash,
  decisions go through the engine).

  The task is read as the actor (a candidate reads it through
  `TaskCandidacy`), and `AshBpmn.complete_task/2` decides who may complete
  it: an **open** task any candidate it does not exclude (the decision claims
  it on the way), a **claimed** one only its holder. Anyone else is refused
  as `Forbidden` and nothing is written. The engine then completes the task
  with the actor as `decided_by`, cancels its timers and advances the token,
  so the process's own service tasks do the work the outcome routes to.
  Nothing here writes the subject directly.

  `HumanTask.resolve` runs here too, with the outcome from its argument:
  `succeeded`, `failed` or `retry` on a task settling an invocation's
  unknown outcome. So does `HumanTask.answer`: outcome `answered`, the
  person's answer as the task's comment, on a task asking them a question
  (an agent's, or an approver's about their request). And
  `HumanTask.request_info`: outcome `request_info`, the approver's question
  as the comment, on an invocation's approval task.

  Four host rules sit on top:

    * **Resolution, input and information tasks.** A task settling an
      invocation's unknown outcome is decided only through `resolve`, and
      `resolve` decides only such a task (`AshEnterprise.Execution.Resolution`);
      a question (an agent's, or an approver's) is completed only through
      `answer`, and `answer` completes only such a task
      (`AshEnterprise.Execution.HumanInput`,
      `AshEnterprise.Execution.InfoRequest`); only an invocation's approval
      task is answered with `request_info`;
    * **Approvals.** An invocation's approval task is decided, or answered with
      `request_info`, only by a person who may approve it at that moment
      (`AshEnterprise.Execution.Approval.may_act?/2`);
    * **Declared outcomes.** `approved` / `rejected` must be outcomes the
      task's step declares (`AshEnterprise.Bpmn.Outcomes`), except on a
      steward-decision task;
    * **Steward decisions.** On a steward-decision task, Approve confirms the
      match and Reject rejects it: the verdict is recorded on the match
      candidate as the person, and that completes the task in the same
      transaction (`AshEnterprise.Mdm.StewardTask`).
  """

  use Ash.Resource.Actions.Implementation

  alias AshEnterprise.Bpmn.{HumanTask, Outcomes}
  alias AshEnterprise.Execution.{Approval, HumanInput, InfoRequest, Resolution}
  alias AshEnterprise.Mdm.StewardTask

  @impl true
  def run(input, opts, context) do
    {outcome, door, comment} =
      case Keyword.fetch!(opts, :outcome) do
        :from_argument ->
          {to_string(input.arguments.outcome), :resolve, input.arguments[:comment]}

        "answered" ->
          {"answered", :answer, input.arguments.answer}

        "request_info" ->
          {"request_info", :request_info, input.arguments.question}

        outcome ->
          {outcome, :decide, input.arguments[:comment]}
      end

    ash_opts = Ash.Context.to_opts(context)

    with {:ok, task} <- Ash.get(HumanTask, input.arguments.record_id, ash_opts) do
      case decide(task, door, outcome, comment, context.actor, ash_opts) do
        {:ok, message} -> {:ok, message}
        {:error, error} -> {:error, Outcomes.refusal(error, :record_id)}
      end
    end
  end

  defp decide(task, door, outcome, comment, actor, opts) do
    with :ok <- Resolution.check(task, door),
         :ok <- HumanInput.check(task, door),
         :ok <- InfoRequest.check(task, door),
         :ok <- may_act(task, actor) do
      decide(task, outcome, comment, actor, opts)
    end
  end

  defp decide(task, outcome, comment, actor, opts) do
    case StewardTask.candidate_id(task) do
      {:ok, candidate_id} ->
        StewardTask.decide(task, candidate_id, outcome, comment, opts)

      :none ->
        with :ok <- Outcomes.check(task, outcome, opts),
             {:ok, _completed} <-
               AshBpmn.complete_task(task,
                 outcome: outcome,
                 comment: comment,
                 actor: actor,
                 tenant: task.organization_id
               ) do
          {:ok, "#{verb(outcome)} — #{task.name}."}
        end
    end
  end

  defp may_act(task, actor) do
    if Approval.may_act?(task, actor.id),
      do: :ok,
      else: {:error, %ArgumentError{message: "not an approver of this request now"}}
  end

  defp verb("approved"), do: "Approved"
  defp verb("rejected"), do: "Rejected"
  defp verb("request_info"), do: "Asked for more information"
  defp verb(other), do: String.capitalize(other)
end
