defmodule AshEnterprise.Bpmn.Changes.RecordUnassignableFinding do
  @moduledoc """
  Raises a compliance finding when the engine records that a task could not be routed to
  anyone:

    * `:no_eligible_candidate`: its candidates, minus its exclusions, left nobody
      (`AshEnterprise.Process.AssignmentResolver.no_eligible_candidate/2`). Filed under
      `task_unassignable`, gap `no_eligible_candidate`.
    * `:escalation_reached_nobody`: an escalation timer fired and found nobody to add
      (`AshEnterprise.Process.AssignmentResolver.escalate/2` answered no manager and an empty
      fallback, or only excluded people). Filed under `task_escalation_unreached`, gap
      `escalation_reached_nobody`, severity `:medium`: the task keeps whoever could already
      act on it, but nobody above them was told.

  A task can also lose its people after it was created: everyone it names has left the role that
  named them, and nobody holds it now. The engine writes no event for that.
  `file_nobody_left/1` files it, once, under `task_nobody_left`, gap `nobody_left`, severity
  `:high`, when `AshEnterprise.Process.CandidateRenewal` finds nobody to name.

  ## Why an `ash_compliance` finding

  It is the record the compliance suite already reads, resolves and exports, and
  `AshCompliance.Processes.Overdue` already files process exceptions there under the same
  rules: the grain is `{organization, control, subject_type, task id}` and the status is
  `:unknown`, because a review nobody could route is a control whose operation is not
  established, not a failed control. A host table would be a second place an auditor has to
  know to look.

  The control is the one the process's pack names (`AshEnterprise.Bpmn.Packs.controls_for_process/1`:
  `CC6.3` for the role-change review), or `process:unassignable` for a process no pack
  names, so the finding cannot disappear. Severity is `:high` when nobody can act on the task
  and `:medium` when it was escalated to the fallback.

  Written in the event's `after_action`, so the finding commits with the task and its event
  or not at all; a write that fails fails the step, and the engine retries it. The finding is
  not resolved when the task is later decided: it records that the review could not be
  routed to its own reviewers, which stays true.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Bpmn.{Definition, HumanTask, Instance, Packs}
  alias AshEnterprise.Process.DefinitionLoader

  @subject_type "task_unassignable"
  @escalation_subject_type "task_escalation_unreached"
  @nobody_left_subject_type "task_nobody_left"
  @kinds [:no_eligible_candidate, :escalation_reached_nobody]
  @unclassified "process:unassignable"

  @doc "The finding subject type a task with nobody eligible is filed under."
  def subject_type, do: @subject_type

  @doc "The finding subject type an escalation that reached nobody is filed under."
  def subject_type(:escalation_reached_nobody), do: @escalation_subject_type
  def subject_type(:no_eligible_candidate), do: @subject_type
  def subject_type(:nobody_left), do: @nobody_left_subject_type

  @doc """
  Files the finding for a waiting task with nobody left to decide it, unless it has one already.
  """
  @spec file_nobody_left(Ash.Resource.record()) :: :ok | {:error, term()}
  def file_nobody_left(%{organization_id: org} = task) when is_binary(org),
    do: file_all(task, :nobody_left, %{}, once?: true)

  def file_nobody_left(_task), do: :ok

  @impl true
  def change(changeset, _opts, _context) do
    if Ash.Changeset.get_attribute(changeset, :kind) in @kinds do
      Ash.Changeset.after_action(changeset, &file_after_action/2)
    else
      changeset
    end
  end

  defp file_after_action(_changeset, event) do
    case file(event) do
      :ok -> {:ok, event}
      {:error, error} -> {:error, error}
    end
  end

  defp file(%{organization_id: org, task_id: task_id} = event)
       when is_binary(org) and is_binary(task_id) do
    HumanTask
    |> Ash.get!(task_id, authorize?: false, tenant: org)
    |> file_all(event.kind, event.data || %{}, once?: false)
  end

  # A standalone approval with no tenant or task cannot be filed against anything; the
  # engine's event is still there.
  defp file(_event), do: :ok

  defp file_all(%{organization_id: org} = task, kind, data, once?: once?) do
    opts = [authorize?: false, tenant: org]

    finding = %{
      severity: severity(kind, data),
      explanation: explanation(kind, task, data),
      at: DateTime.utc_now(),
      once?: once?
    }

    task
    |> process_key(org, opts)
    |> Packs.controls_for_process()
    |> case do
      [] -> [@unclassified]
      controls -> controls
    end
    |> Enum.reduce_while(:ok, fn control, :ok ->
      case file_one(org, control, kind, task.id, finding) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp file_one(org, control, kind, task_id, finding) do
    grain = %{
      organization_id: org,
      control_id: control,
      subject_type: subject_type(kind),
      subject_id: task_id
    }

    with {:ok, row} <- AshCompliance.Domain.upsert_finding_grain(grain, authorize?: false) do
      if finding.once? and row.first_seen_at, do: :ok, else: write(row, kind, finding)
    end
  end

  defp write(row, kind, %{at: now} = finding) do
    first_seen = if row.first_seen_at, do: [], else: [{:set, :first_seen_at, now}]

    ops =
      first_seen ++
        [
          {:set, :status, :unknown},
          {:set, :severity, finding.severity},
          {:set, :gap, to_string(kind)},
          {:set, :last_seen_at, now},
          {:set, :resolved_at, nil},
          {:set, :explanation, finding.explanation}
        ]

    case AshCompliance.Domain.apply_finding_ops(row, ops, authorize?: false) do
      {:ok, _finding} -> :ok
      error -> error
    end
  end

  defp process_key(%{instance_id: nil}, _org, _opts), do: nil

  defp process_key(%{instance_id: instance_id}, org, opts) do
    with {:ok, instance} <- Ash.get(Instance, instance_id, opts),
         {:ok, definition} <-
           DefinitionLoader.load(Definition, instance.definition_id, instance, %{tenant: org}) do
      definition.key
    else
      _ -> nil
    end
  end

  defp severity(:escalation_reached_nobody, _data), do: :medium
  defp severity(:nobody_left, _data), do: :high
  defp severity(:no_eligible_candidate, %{"escalated" => true}), do: :medium
  defp severity(:no_eligible_candidate, _data), do: :high

  defp explanation(:escalation_reached_nobody, task, data) do
    why =
      case data do
        %{"reason" => "no_escalate_callback"} ->
          "the process has no escalation handler"

        %{"refused" => [_ | _] = refused} ->
          "everyone it named (#{length(refused)}) is excluded from the task"

        _nobody ->
          "it found no manager in the organization and the fallback named nobody"
      end

    "Escalation of task #{task.id} (#{task.name}) reached nobody: #{why}. " <>
      "The task keeps its #{data["candidates"] || 0} #{plural(data["candidates"] || 0, "candidate")}."
  end

  defp explanation(:nobody_left, task, _data) do
    "Task #{task.id} (#{task.name}) has nobody left to decide it: none of the people it names " <>
      "still qualifies, and its clauses name nobody else now. Give somebody the role it asks for."
  end

  defp explanation(:no_eligible_candidate, task, data) do
    candidates = data["candidates"] || 0
    fallback = data["fallback"] || 0

    routed =
      if data["escalated"] == true,
        do: "escalated to #{fallback} fallback #{plural(fallback, "reviewer")}",
        else: "the fallback named nobody, so nobody can act on it"

    failed = if data["error"], do: " The fallback failed: #{data["error"]}.", else: ""

    "No eligible reviewer for task #{task.id} (#{task.name}): " <>
      "its #{candidates} #{plural(candidates, "candidate")} #{if candidates == 1, do: "was", else: "were"} " <>
      "all excluded; #{routed}.#{failed}"
  end

  defp plural(1, word), do: word
  defp plural(_count, word), do: word <> "s"
end
