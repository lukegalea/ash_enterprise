defmodule AshEnterprise.Process.CandidateStanding do
  @moduledoc """
  Whether a person still qualifies for a human task.

  Who may act on a task is written down when the task is created
  (`AshEnterprise.Process.AssignmentResolver`). `ash_bpmn` asks here, through
  `AssignmentResolver.still_candidate/2`, each time somebody claims a task, completes one or is
  part of a delegation, in the act's own transaction. It asks only after the rows, or the
  claim, have admitted the person, so an answer here can refuse them and never admit anybody.

  ## What is asked

  The person's account is active, and one of the things that made them a candidate still holds,
  by the rule that named them:

  | Basis | Still holds while |
  |---|---|
  | `role` | they are an active person of the organization, and their own assignment of the role is in force (`AshEnterprise.Security.UserRole.in_force`) |
  | `manager_of` | they are an active person of the organization, and the manager of one of the people the basis names |
  | `user` | the account is active: the record named the person |
  | a team's row | they are a member of the team, and the team is not archived |

  A row given by the fallback or by an escalation has the same bases and is asked the same way.

  ## Rows that do not say what named them

  A row written before rows carried a basis has none. What named it is worked out from the task:

    * **a process's task**: the clauses of its step, in the definition the instance runs. A
      `user` or `manager_of` clause is resolved again against the record as it is now. When a
      step has only `user` clauses the row can only be theirs, so it stands.
    * **a task with no process**: an approval's clauses are those of the rule in force
      (`AshEnterprise.Execution.Approval.candidate_clauses/1`), a resolution's the
      administrators (`AshEnterprise.Execution.Resolution.candidate_clauses/0`), and a question's
      the person asked.
    * **a fallback's row**: `AssignmentResolver.fallback_specs/0`.
    * **an escalation's row**: the manager of any other person the task names or is held by, or
      the fallback.

  A row none of these explains is refused.

  ## Who the task excludes

  The engine compares the exclusions written on the task when it was created. The step's
  exclusions are asked again here as well, so a person or team they name today is refused:
  somebody who has joined the team a review is about, or the subject's manager of now. This
  refuses more people than the written ones and never fewer. Exclusions that cannot be read are
  no answer, as for any other read here.

  ## Locks

  Inside a transaction the person and the assignment are read `FOR SHARE`, after the tenant's
  audit lock (`AshEnterprise.Audit.LockOrder`), so an act and the end of what allowed it happen
  one after the other. Outside one (a page that shows who may act) nothing is locked.

  This reads, and it is no policy check: it runs once per act, never per row of a read.
  """

  require Ash.Query
  require Logger

  alias AshBpmn.{Candidacy, Scope}
  alias AshEnterprise.Accounts.{Team, User}
  alias AshEnterprise.Audit.LockOrder
  alias AshEnterprise.Bpmn.{Definition, Instance, TaskCandidate}
  alias AshEnterprise.Execution.{Approval, HumanInput, InfoRequest, Invocation, Resolution}

  alias AshEnterprise.Process.{
    AssignmentResolver,
    DefinitionLoader,
    EngineContext,
    RecordedSubject,
    TenantPeople
  }

  alias AshEnterprise.Repo
  alias AshEnterprise.Security.{ActorContext, UserRole}

  @invocation to_string(Invocation)
  @approval_key Approval.key()
  @questions [HumanInput.key(), InfoRequest.key()]

  @doc "`AshBpmn.AssignmentResolver`'s `still_candidate/2`. See the moduledoc."
  @spec check(AshBpmn.AssignmentResolver.candidacy(), map()) :: :ok | {:error, String.t()}
  def check(%{candidates: []}, _ctx), do: {:error, "the task has no candidate row for them"}

  def check(%{principal: %{type: :team, id: id} = team, task: task}, ctx) do
    cond do
      not team?(id, ctx) -> {:error, "the team no longer exists"}
      excluded_today?(task, team, ctx) -> {:error, "the task excludes the team"}
      true -> :ok
    end
  end

  def check(%{principal: %{type: :user, id: id} = person} = candidacy, ctx) do
    cond do
      not active?(id, ctx) ->
        {:error, "their account is not active"}

      not Enum.any?(candidacy.candidates, &holds?(&1, id, candidacy.task, ctx)) ->
        {:error, "what made them a candidate no longer holds"}

      excluded_today?(candidacy.task, person, ctx) ->
        {:error, "the task excludes them"}

      true ->
        :ok
    end
  end

  @doc """
  Whether `principal` could do `act` on `task` now: one of its candidates, not excluded, who
  still qualifies, and on an invocation's approval somebody who may approve it
  (`AshEnterprise.Execution.Approval.may_act?/2`). It does not look at who holds the task.
  `:unknown` when it could not be asked, which says nothing about them.
  """
  @spec standing(Ash.Resource.record(), %{type: :user | :team, id: Ash.UUID.t()}, atom()) ::
          :qualifies | :refused | :unknown
  def standing(task, principal, act) do
    with true <- principal.type == :team or Approval.may_act?(task, principal.id),
         :ok <- AshBpmn.still_candidate(task, principal, act: act, tenant: task.organization_id) do
      :qualifies
    else
      false ->
        :refused

      {:error, %ArgumentError{}} ->
        :refused

      {:error, error} ->
        unknown(task, error)
    end
  rescue
    error -> unknown(task, error)
  end

  defp unknown(task, error) do
    Logger.warning(
      "candidate standing: task #{task.id} could not be asked about: #{inspect(error.__struct__)}"
    )

    :unknown
  end

  @doc "Whether `standing/3` is `:qualifies`."
  @spec qualifies?(Ash.Resource.record(), %{type: :user | :team, id: Ash.UUID.t()}, atom()) ::
          boolean()
  def qualifies?(task, principal, act), do: standing(task, principal, act) == :qualifies

  @doc """
  Whether `task` leaves `principal` in: neither the exclusions written on it nor those its step
  answers today (`exclusions/2`) name them. False also when that could not be read.
  """
  @spec admits?(Ash.Resource.record(), %{type: :user | :team, id: Ash.UUID.t()}) :: boolean()
  def admits?(task, principal) do
    {_specs, ctx} = clauses(task)
    not excluded?(task, principal, exclusions(task, ctx), ctx)
  rescue
    error ->
      unknown(task, error)
      false
  end

  @doc """
  The ids `task`'s step excludes as its exclusions answer today, in the context `clauses/1`
  returns or the engine passes. None for a task with no process: who an approval excludes is
  part of `Approval.may_act?/2`, and no other excludes anybody. A read that fails raises.
  """
  @spec exclusions(Ash.Resource.record(), map()) :: [Ash.UUID.t()]
  def exclusions(%{instance_id: nil}, _ctx), do: []

  def exclusions(task, ctx) do
    {:ok, ids} = AssignmentResolver.exclusions(step(task, ctx)["exclusions"] || [], ctx)
    ids
  end

  @doc """
  Whether the exclusions written on `task`, or `today`'s, name `principal`: themselves, or a
  team they are in now.
  """
  @spec excluded?(Ash.Resource.record(), map(), [Ash.UUID.t()], map()) :: boolean()
  def excluded?(task, principal, today, ctx) do
    principals = Candidacy.for_principal(principal, Scope.from_record(task, tenant: ctx.tenant))

    Candidacy.excluded?(
      %{excluded_principal_ids: today ++ (task.excluded_principal_ids || [])},
      principals
    )
  end

  # The step is read last, for somebody who would otherwise qualify. The engine has already
  # asked about the exclusions written on the task.
  defp excluded_today?(%{instance_id: nil}, _principal, _ctx), do: false

  defp excluded_today?(task, principal, ctx) do
    case exclusions(task, ctx) do
      [] -> false
      today -> excluded?(task, principal, today, ctx)
    end
  end

  @doc """
  The clauses that name `task`'s candidates, with the context `AssignmentResolver.candidates/2`
  reads them in: its step's, or those of a task with no process (see the moduledoc). None for a
  question, which was asked of one person.
  """
  @spec clauses(Ash.Resource.record()) :: {[map()], map()}
  def clauses(%{instance_id: nil} = task) do
    ctx = %{
      tenant: task.organization_id,
      task: task,
      instance: nil,
      subject: AshBpmn.Subject.load(task, AshBpmn.Scope.from_record(task))
    }

    specs = standalone_clauses(task, ctx)
    {if(task.node_id in @questions, do: [], else: specs), ctx}
  end

  def clauses(task) do
    tenant = task.organization_id
    instance = Ash.get!(Instance, task.instance_id, authorize?: false, tenant: tenant)
    ctx = %{tenant: tenant, task: task, instance: instance}

    subject =
      AshBpmn.Subject.load(instance, AshBpmn.Scope.from_record(instance)) ||
        RecordedSubject.load(ctx)

    {step(task, ctx)["candidates"] || [], Map.put(ctx, :subject, subject)}
  end

  # The task's step, in the definition its instance runs.
  defp step(task, %{instance: instance, tenant: tenant}) do
    {:ok, definition} =
      DefinitionLoader.load(Definition, instance.definition_id, instance, %{tenant: tenant})

    get_in(definition.graph, ["nodes", task.node_id]) || %{}
  end

  # -- what still holds -----------------------------------------------------------

  defp holds?(%{type: :team, id: team_id}, person_id, _task, ctx),
    do: team_id in ActorContext.team_ids_for(person_id, EngineContext.tenant(ctx))

  # `%{}` is an answer that gave no basis, beside one that did: a row of before, which an
  # escalation has since named again.
  defp holds?(%{basis: bases, source: source}, person_id, task, ctx) do
    Enum.any?(bases || [%{}], fn
      none when none == %{} ->
        source |> bases(person_id, task, ctx) |> Enum.any?(&basis_holds?(&1, person_id, ctx))

      basis ->
        basis_holds?(basis, person_id, ctx)
    end)
  end

  defp basis_holds?(%{"kind" => "user"}, _person_id, _ctx), do: true

  defp basis_holds?(%{"kind" => "role", "of" => role_name}, person_id, ctx),
    do: member?(person_id, ctx) and holds_role?(person_id, role_name, ctx)

  defp basis_holds?(%{"kind" => "manager_of", "people" => people}, person_id, ctx),
    do: member?(person_id, ctx) and manages?(person_id, people, ctx)

  defp basis_holds?(basis, _person_id, _ctx) do
    Logger.warning("candidate standing: unknown basis #{inspect(basis)}; it admits nobody")
    false
  end

  defp active?(person_id, ctx) do
    User
    |> Ash.Query.filter(id == ^person_id and lifecycle_status == :active)
    |> exists?(ctx)
  end

  defp member?(person_id, ctx),
    do: TenantPeople.active_users([person_id], EngineContext.tenant(ctx)) != []

  defp holds_role?(person_id, role_name, ctx) do
    UserRole
    |> Ash.Query.for_read(:in_force)
    |> Ash.Query.filter(user_id == ^person_id and exists(role, name == ^role_name))
    |> exists?(ctx)
  end

  defp manages?(person_id, people, ctx) do
    User
    |> Ash.Query.filter(id in ^people and manager_id == ^person_id)
    |> exists?(ctx)
  end

  defp team?(team_id, ctx), do: Team |> Ash.Query.filter(id == ^team_id) |> exists?(ctx)

  # A lock needs the rows, so this reads them rather than asking whether there are any.
  defp exists?(query, ctx) do
    opts = EngineContext.engine_opts(ctx)

    query
    |> Ash.Query.select([:id])
    |> share(opts[:tenant])
    |> Ash.read!(opts) != []
  end

  defp share(query, tenant) do
    if Repo.in_transaction?(),
      do: LockOrder.lock_rows(query, "FOR SHARE", tenant),
      else: query
  end

  # -- a row with no basis --------------------------------------------------------

  defp bases(:fallback, person_id, _task, ctx),
    do: clause_bases(AssignmentResolver.fallback_specs(), person_id, ctx)

  defp bases(:escalation, person_id, task, ctx) do
    [
      %{"kind" => "manager_of", "people" => people_of(task, ctx)}
      | clause_bases(AssignmentResolver.fallback_specs(), person_id, ctx)
    ]
  end

  defp bases(:clause, person_id, %{instance_id: nil} = task, ctx),
    do: task |> standalone_clauses(ctx) |> clause_bases(person_id, ctx)

  defp bases(:clause, person_id, _task, ctx),
    do: clause_bases(ctx.candidate_specs, person_id, ctx)

  defp standalone_clauses(%{node_id: key}, _ctx) when key in @questions,
    do: [%{"kind" => "user"}]

  defp standalone_clauses(%{node_id: @approval_key, subject_type: @invocation} = task, ctx) do
    Invocation
    |> Ash.get!(task.subject_id, authorize?: false, tenant: EngineContext.tenant(ctx))
    |> Approval.candidate_clauses()
  end

  defp standalone_clauses(task, _ctx),
    do: if(Resolution.task?(task), do: Resolution.candidate_clauses(), else: [])

  # The bases the clauses would give the person today. A role's is asked about afterwards, so
  # its other holders are not read.
  defp clause_bases(specs, person_id, ctx) do
    if specs != [] and Enum.all?(specs, &(&1["kind"] == "user")),
      do: [%{"kind" => "user"}],
      else: Enum.flat_map(specs, &clause_basis(&1, person_id, ctx))
  end

  defp clause_basis(%{"kind" => "role"} = spec, _person_id, _ctx),
    do: [%{"kind" => "role", "of" => spec["of"] || spec["role"]}]

  defp clause_basis(spec, person_id, ctx) do
    named = AssignmentResolver.candidates!([spec], Map.put(ctx, :subject, subject(ctx)))
    for %{type: :user, id: ^person_id, basis: basis} <- named, do: basis
  end

  # The engine reads the record as it is now; one that is gone is read from its events.
  defp subject(ctx), do: ctx.subject || RecordedSubject.load(ctx)

  # Everybody the task names, and whoever holds it: an escalation adds their managers.
  defp people_of(task, ctx) do
    named =
      TaskCandidate
      |> Ash.Query.filter(task_id == ^task.id and principal_type == :user)
      |> Ash.Query.select([:principal_id])
      |> Ash.read!(authorize?: false, tenant: EngineContext.tenant(ctx))
      |> Enum.map(& &1.principal_id)

    if task.assignee_type == :user, do: [task.assignee_id | named], else: named
  end
end
