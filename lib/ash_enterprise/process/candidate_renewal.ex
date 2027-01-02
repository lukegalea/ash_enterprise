defmodule AshEnterprise.Process.CandidateRenewal do
  @moduledoc """
  Names a waiting task's candidates again, from its own clauses as they answer today.

  Who may act on a task is written down when the task is created
  (`AshEnterprise.Process.AssignmentResolver`), and each of them is asked about again at every
  act (`AshEnterprise.Process.CandidateStanding`). Somebody given the role after the task was
  created is on no row, so a task whose first candidates have all left their role would wait
  for nobody. Two moments name the present holders again:

    * a claim is freed from a holder who no longer qualifies (`HumanTask.release_claim`), in
      the same transaction;
    * nobody is left: no candidate of a waiting task qualifies. `sweep/1` looks for these once
      an hour (`AshEnterprise.Process.CandidateRenewalWorker`).

  The rules are those of the task's creation: its step's clauses, or an approval's under the
  rule in force, minus everybody the task excludes, as written on it and as its step answers today, and the
  fallback when that leaves nobody
  (`AssignmentResolver.fallback_specs/0`). On an invocation's approval a person is named only if
  they may approve it (`AshEnterprise.Execution.Approval.may_act?/2`). A candidate who still
  qualifies keeps their row; one who was named for a reason that has ended, and is named for
  another today, gets a new one. Nobody is taken off, and a claim is never touched.

  When the clauses and the fallback name nobody either, a finding says that the task has nobody
  left (`AshEnterprise.Bpmn.Changes.RecordUnassignableFinding.file_nobody_left/1`), once.

  A question is asked of one person, so it is never given to another.
  """

  require Ash.Query
  require Logger

  alias AshEnterprise.Audit.LockOrder
  alias AshEnterprise.Bpmn.Changes.RecordUnassignableFinding
  alias AshEnterprise.Bpmn.{HumanTask, TaskCandidate}
  alias AshEnterprise.Execution.Approval
  alias AshEnterprise.Process.{AssignmentResolver, CandidateStanding}
  alias AshEnterprise.Repo

  @doc """
  Writes the candidates `task`'s clauses name today and it does not have, and returns their ids.
  Call it in a transaction that holds the tenant's audit lock.
  """
  @spec renew(Ash.Resource.record()) :: [Ash.UUID.t()]
  def renew(task) do
    rows = Map.new(rows(task), &{principal(&1), &1})

    for {principal, bases} <- named(task),
        not is_map_key(rows, principal) or
          CandidateStanding.standing(task, principal, :claim) == :refused do
      with %{^principal => row} <- rows, do: Ash.destroy!(row, system(task))

      TaskCandidate.create!(
        %{
          task_id: task.id,
          principal_type: principal.type,
          principal_id: principal.id,
          basis: bases
        },
        system(task)
      )

      principal.id
    end
  end

  @doc """
  Renews the candidates of every waiting task of `tenant` that has nobody left, and files the
  finding for each that still has nobody. Returns `%{renewed: n, nobody: n, failed: n}`. A task
  that fails is logged and the rest go on.
  """
  @spec sweep(Ash.UUID.t()) :: %{atom() => non_neg_integer()}
  def sweep(tenant) do
    for %{id: id} = task <- waiting(tenant), nobody_left?(task), reduce: tally() do
      tally -> Map.update!(tally, sweep_one(id, tenant), &(&1 + 1))
    end
  end

  defp tally, do: %{renewed: 0, nobody: 0, moved_on: 0, failed: 0}

  # Asked again under the audit lock: the task may have been decided, or its holder's role
  # given back, since it was listed.
  defp sweep_one(id, tenant) do
    {:ok, outcome} =
      Repo.transaction(fn ->
        :ok = LockOrder.audit_lock!(tenant)
        task = Ash.get!(HumanTask, id, authorize?: false, tenant: tenant)

        cond do
          task.status not in [:open, :claimed] or not nobody_left?(task) -> :moved_on
          renew(task) != [] -> :renewed
          true -> nobody(task)
        end
      end)

    outcome
  rescue
    error ->
      Logger.warning("candidate renewal failed for task #{id}: #{inspect(error.__struct__)}")
      :failed
  end

  defp nobody(task) do
    :ok = RecordUnassignableFinding.file_nobody_left(task)
    :nobody
  end

  @doc """
  Whether nobody can finish `task`: its holder does not qualify, and no candidate does. A team's
  row counts as somebody while the team exists, and so does a person who could not be asked
  about.
  """
  @spec nobody_left?(Ash.Resource.record()) :: boolean()
  def nobody_left?(%{status: :claimed} = task) do
    holder = %{type: task.assignee_type, id: task.assignee_id}
    CandidateStanding.standing(task, holder, :complete) == :refused and no_candidate?(task)
  end

  def nobody_left?(task), do: no_candidate?(task)

  defp no_candidate?(task) do
    Enum.all?(rows(task), &(CandidateStanding.standing(task, principal(&1), :claim) == :refused))
  end

  # Each principal the clauses name today, with everything that names them, minus everybody the
  # act would refuse as excluded: by what is written on the task, or by what its step excludes
  # today. Exclusions that cannot be read raise, and nobody is named.
  defp named(task) do
    {specs, ctx} = CandidateStanding.clauses(task)
    today = CandidateStanding.exclusions(task, ctx)

    case eligible(specs, task, today, ctx) do
      [] when specs != [] -> eligible(AssignmentResolver.fallback_specs(), task, today, ctx)
      named -> named
    end
  end

  defp eligible(specs, task, today, ctx) do
    specs
    |> AssignmentResolver.candidates!(ctx)
    |> Enum.group_by(&Map.take(&1, [:type, :id]), & &1.basis)
    |> Enum.filter(fn {principal, _bases} ->
      not CandidateStanding.excluded?(task, principal, today, ctx) and
        (principal.type == :team or Approval.may_act?(task, principal.id))
    end)
  end

  defp waiting(tenant) do
    HumanTask
    |> Ash.Query.filter(status in [:open, :claimed])
    |> Ash.Query.sort(created_on: :asc, id: :asc)
    |> Ash.read!(authorize?: false, tenant: tenant)
  end

  defp rows(task) do
    TaskCandidate
    |> Ash.Query.filter(task_id == ^task.id)
    |> Ash.read!(system(task))
  end

  defp principal(row), do: %{type: row.principal_type, id: row.principal_id}

  defp system(task), do: [authorize?: false, tenant: task.organization_id]
end
