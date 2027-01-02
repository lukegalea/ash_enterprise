defmodule AshEnterprise.Process.AssignmentResolver do
  @moduledoc """
  Turns a diagram's candidate clauses into the set of principals who may act on a task.

  `ash_bpmn` refuses to know what a manager is, or what "the Requisition Approver role, scoped
  to the owning business unit" means. Those are facts about *this* organization's model, so
  this module is where a clause like `kind="manager_of" of="subject.created_by_id"` becomes a
  list of user ids — and it is the single most consequential integration point in the whole
  adoption, because it is where the authorization model gets inverted.

  ## The inversion, and why it is paid for once

  `AshEnterprise.Security.ActorContext` answers *what can this actor reach*. A task list needs
  the opposite: *who can reach this task*. There is no cheap way to run the grant model
  backwards per request, so the inversion happens **once, when the task is created**, and its
  answer is written down as `TaskCandidate` rows.

  Three things follow, and each solves a problem that would otherwise be a compromise:

    * The task list is one indexed join on the actor's `principal_ids`, which `ActorContext`
      already computes. No policy evaluation per row, so
      [thesis 3](../../../docs/manifesto/03-authorization-is-data.md)'s performance rule is
      respected rather than excepted.
    * Maker-checker becomes **subtraction during data construction** rather than a `forbid_if`.
      `excluding` removes principals before the rows are written, so the policy that guards
      claiming a task stays a pure union of grants and the additive model survives intact.
    * Delegation is a row, not a rule change.

  ## Who a clause names

  | Clause | Names |
  |---|---|
  | `role` | the active people of the organization whose own assignment of the role is in force (`AshEnterprise.Security.UserRole.in_force`); a role held through a team names nobody |
  | `manager_of` | that person's manager, when an active person of the organization |
  | `user` | the person the record names, as it names them |
  | `team` | the team; who acts for it is asked when somebody acts (`team_ids/2`) |

  Each principal carries a `:basis`, the clause that named them, which `ash_bpmn` keeps on the
  candidate row.

  ## Honest limits

  **Staleness.** A candidate set resolved on Monday does not know about Tuesday's
  reorganisation. The rows are an index, not the authority: `ash_bpmn` itself compares an act
  with the rows alone, and asks `still_candidate/2` at every claim, completion and delegation
  whether what made the person a candidate still holds
  (`AshEnterprise.Process.CandidateStanding`). The rows do not change, so a list still shows a
  task to somebody whose claim of it is then refused. A person who came to hold the role after
  the task was created is no candidate for it until the task is freed from a holder who no longer
  qualifies, or has nobody left: then its clauses are resolved again
  (`AshEnterprise.Process.CandidateRenewal`).

  **Cardinality.** `role: "Employee"` at organization scope on a large tenant would materialise
  one row per user per task. `@max_candidates` refuses loudly above a bound rather than
  quietly making this the largest table in the database. Refusing is the right failure: a task
  nobody can claim is visible in minutes, a table that grows without limit is visible in
  months.

  ## Never queries in a policy

  This module *does* query, and that is not a contradiction. Non-negotiable #3 forbids a
  **policy check** from querying, because that runs per row per request. This runs once per
  task, in a background job, and writes its answer down precisely so that the policy check
  afterwards does not have to.
  """

  @behaviour AshBpmn.AssignmentResolver

  require Ash.Query
  require Logger

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Process.{CandidateStanding, EngineContext, TenantPeople}
  alias AshEnterprise.Security.UserRole

  # Above this, materialising is the wrong strategy and pretending otherwise makes a table
  # nobody meant to create. See "Honest limits".
  @max_candidates 5_000

  @impl true
  def candidates(specs, ctx) do
    # Somebody two clauses name comes back twice, once with each basis: losing one of the two
    # is not losing the other. `ash_bpmn` writes them one row.
    resolved = specs |> Enum.flat_map(&resolve_clause(&1, ctx)) |> Enum.uniq()
    count = resolved |> Enum.uniq_by(&{&1.type, &1.id}) |> length()

    if count > @max_candidates do
      {:error,
       {:too_many_candidates, count, @max_candidates,
        "refusing to materialise a candidate list this large; narrow the clause's scope"}}
    else
      {:ok, resolved}
    end
  end

  @doc """
  `candidates/2` for asking who the clauses name today rather than for opening a task: a role
  or a person that could not be read raises. Opening a task goes on without that clause, and the task then
  shows that nobody was named; here the same answer would say that somebody lost the role.
  """
  @spec candidates!([map()], map()) :: [map()]
  def candidates!(specs, ctx) do
    {:ok, named} = candidates(specs, Map.put(ctx, :on_read_error, :raise))
    named
  end

  @doc """
  Whether a person still qualifies for a task, asked by `ash_bpmn` at every act on one, in the
  act's transaction: `AshEnterprise.Process.CandidateStanding.check/2`.
  """
  @impl true
  defdelegate still_candidate(candidacy, ctx), to: CandidateStanding, as: :check

  # A subject that is not loaded is read from its audit events: a review of a grant takes the
  # people it concerns from the event that started it.
  @impl true
  def exclusions(specs, ctx) do
    ctx =
      if is_nil(ctx[:subject]) and Enum.any?(specs, &names_subject?/1),
        do: Map.put(ctx, :subject, AshEnterprise.Process.RecordedSubject.load(ctx)),
        else: ctx

    {:ok, specs |> Enum.flat_map(&resolve_exclusion(&1, ctx)) |> Enum.uniq()}
  end

  # ── nobody eligible ──────────────────────────────────────────────────────

  @default_fallback [%{"kind" => "role", "of" => "Platform Operator"}]

  @doc """
  Who gets a task whose candidates, minus its exclusions, left nobody: the
  clauses in `fallback_specs/0`, resolved in the task's tenant like any other
  clause.

  The case this answers was found on a real deployment: a tenant's only
  Administrator granted a role, the review excluded the granter, and the task
  had no candidates. `ash_bpmn` subtracts the exclusions from this answer again
  (so the granter and the person the change is about never come back in
  through it), writes the task with whoever remains and records a
  `:no_eligible_candidate` event, from which
  `AshEnterprise.Bpmn.Changes.RecordUnassignableFinding` raises a finding in
  the same transaction. A fallback that resolves nobody is still recorded:
  the task exists, nobody can act on it, and the finding says so.
  """
  @impl true
  def no_eligible_candidate(_info, ctx), do: candidates(fallback_specs(), ctx)

  @doc """
  The candidate clauses a task with nobody eligible falls back to.

  Configured as `config :ash_enterprise, #{inspect(__MODULE__)}, no_eligible_candidate: [...]`,
  in the clause shape a diagram uses. Defaults to the `Platform Operator` role
  (`mix ash_enterprise.platform.grant_operator`). That role is held in the
  operator's own tenant, so in any other tenant the default resolves nobody
  unless that tenant has a role of the same name: a fallback never crosses
  tenants.
  """
  @spec fallback_specs() :: [map()]
  def fallback_specs do
    :ash_enterprise
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:no_eligible_candidate, @default_fallback)
  end

  # ── escalation ───────────────────────────────────────────────────────────

  @doc """
  Whom an escalation timer adds to a task (`ash_bpmn` DESIGN.md §11.6): the manager
  (`User.manager_id`) of the person holding it, or, while nobody has claimed it, the managers
  of its user candidates.

  A manager the task excludes is no answer: the requester's own manager may be the
  requester. When no manager is left, or none is found, the task falls back to the same
  clauses as a task with nobody eligible (`fallback_specs/0`), minus the exclusions again.
  `{:ok, []}` is an escalation that reached nobody: the engine records
  `:escalation_reached_nobody`, and `AshEnterprise.Bpmn.Changes.RecordUnassignableFinding`
  raises a finding from it.

  Everyone returned is an active member of the task's organization
  (`AshEnterprise.Process.TenantPeople`): a manager whose home business unit is in another
  organization is never returned. Read as the platform's process actor in `ctx.tenant`. The
  engine adds what this returns as candidates, and never removes a candidate or the
  assignee: an escalation widens who may act on the task.
  """
  @impl true
  def escalate(task, ctx) do
    case EngineContext.tenant(ctx) do
      nil ->
        {:error, :no_tenant}

      tenant ->
        excluded = MapSet.new(ctx[:exclusions] || Map.get(task, :excluded_principal_ids) || [])

        task
        |> escalation_from(ctx)
        |> TenantPeople.managers(tenant)
        |> Enum.map(fn {manager, people} -> manager(manager, people) end)
        |> Enum.reject(&MapSet.member?(excluded, &1.id))
        |> case do
          [] -> escalation_fallback(excluded, Map.put(ctx, :tenant, tenant))
          managers -> {:ok, managers}
        end
    end
  end

  # The person holding the task; while nobody has claimed it, its user candidates. A team
  # has no manager.
  defp escalation_from(%{status: :claimed, assignee_type: :user, assignee_id: id}, _ctx)
       when is_binary(id),
       do: [id]

  defp escalation_from(%{status: :claimed}, _ctx), do: []

  defp escalation_from(_task, ctx) do
    for %{type: :user, id: id} <- ctx[:candidates] || [], do: id
  end

  defp escalation_fallback(excluded, ctx) do
    with {:ok, fallback} <- candidates(fallback_specs(), ctx) do
      {:ok, Enum.reject(fallback, &MapSet.member?(excluded, &1.id))}
    end
  end

  # ── who a person acts as ─────────────────────────────────────────────────

  @doc """
  The teams a person acts for, so the engine's candidacy checks
  (`AshBpmn.Candidacy`) match `:team` candidate rows and team assignees.

  Answered without a query whenever the answer is already known: a principal
  map that carries `:team_ids` (as `AshEnterprise.Security.ActorContext`
  passes while it is being built), or an actor carrying its precomputed
  `ActorContext`. Otherwise — a delegate named by id, an actor built outside a
  request — the person's team memberships are read once, as the system, in
  the tenant. This runs once per claim, completion or delegation, never in a
  policy check.
  """
  @impl true
  def team_ids(principal, ctx) do
    case principal do
      %{team_ids: ids} when is_list(ids) ->
        ids

      %{__ash_platform_context__: %AshEnterprise.Security.ActorContext{team_ids: ids}} ->
        ids

      %{id: id} when is_binary(id) ->
        AshEnterprise.Security.ActorContext.team_ids_for(id, ctx[:tenant])

      _nobody ->
        []
    end
  end

  # ── candidate clauses ────────────────────────────────────────────────────

  # The vocabulary is deliberately small. Every clause here is a fact this organization's
  # model can answer; anything else is a modelling question rather than a missing feature, and
  # an unknown clause is logged and contributes nobody rather than silently widening access.
  defp resolve_clause(%{"kind" => "user", "of" => path}, ctx) do
    case principal_from_path(path, ctx) do
      nil -> []
      id -> [%{type: :user, id: id, basis: %{"kind" => "user"}}]
    end
  end

  defp resolve_clause(%{"kind" => "manager_of", "of" => path}, ctx) do
    with id when not is_nil(id) <- principal_from_path(path, ctx),
         %User{manager_id: manager_id} when not is_nil(manager_id) <- load_user(id, ctx) do
      for manager <- people([manager_id], ctx), do: manager(manager, [id])
    else
      _ -> []
    end
  end

  defp resolve_clause(%{"kind" => "role"} = spec, ctx) do
    role_name = spec["of"] || spec["role"]

    UserRole
    |> Ash.Query.for_read(:in_force)
    |> Ash.Query.filter(role.name == ^role_name)
    |> Ash.Query.select([:user_id])
    |> Ash.read!(read_opts(ctx))
    |> Enum.map(& &1.user_id)
    |> people(ctx)
    |> Enum.map(&%{type: :user, id: &1.id, basis: %{"kind" => "role", "of" => role_name}})
  rescue
    e ->
      if ctx[:on_read_error] == :raise, do: reraise(e, __STACKTRACE__)
      Logger.warning("assignment resolver: role clause failed: #{Exception.message(e)}")
      []
  end

  defp resolve_clause(%{"kind" => "team", "of" => team_id}, _ctx) do
    [%{type: :team, id: team_id, basis: %{"kind" => "team"}}]
  end

  defp resolve_clause(spec, _ctx) do
    Logger.warning("assignment resolver: unknown candidate clause #{inspect(spec)}; ignoring")
    []
  end

  # The active people of the task's organization among `ids`, as an escalation answers them.
  defp people(ids, ctx), do: TenantPeople.active_users(ids, EngineContext.tenant(ctx))

  # A manager is a candidate as the manager of these people.
  defp manager(%User{id: id}, people),
    do: %{type: :user, id: id, basis: %{"kind" => "manager_of", "people" => people}}

  # ── exclusions ───────────────────────────────────────────────────────────

  defp names_subject?(%{"who" => who}), do: names_subject?(who)
  defp names_subject?("subject." <> _field), do: true
  defp names_subject?(who), do: who in ["team_grantees", "role_holders"]

  # Maker-checker. Applied by `ash_bpmn` as a subtraction from the candidate set, which is why
  # no deny rule ever reaches the policy engine.
  #
  # `"team_grantees"`: the people the subject hands a role to through a team -- every member
  # of the team a `TeamRole` assigns to, or of a `Team` restored. A review of such a grant is
  # offered to none of them, as a review of a person's own role is not offered to that person.
  # Any other subject has none.
  defp resolve_exclusion(%{"who" => "team_grantees"}, ctx) do
    case Map.get(ctx, :subject) do
      %AshEnterprise.Security.TeamRole{team_id: team_id} -> team_member_ids(team_id, ctx)
      %AshEnterprise.Accounts.Team{id: team_id} -> team_member_ids(team_id, ctx)
      _other -> []
    end
  end

  # `"role_holders"`: the people assigned the role a `RolePrivilege` grants to, or a `Role`
  # that was restored, directly or through a team
  # (`AshEnterprise.Security.PrivilegedRoles.holder_ids/2`, which names them also while the
  # role is deleted again). A review of what made their role privileged, or of the restore
  # that gave it back to them, is offered to none of them. Any other subject has none.
  defp resolve_exclusion(%{"who" => "role_holders"}, ctx) do
    case Map.get(ctx, :subject) do
      %AshEnterprise.Security.RolePrivilege{role_id: role_id} ->
        AshEnterprise.Security.PrivilegedRoles.holder_ids(role_id, read_opts(ctx))

      %AshEnterprise.Security.Role{id: role_id} ->
        AshEnterprise.Security.PrivilegedRoles.holder_ids(role_id, read_opts(ctx))

      _other ->
        []
    end
  end

  # `"changed_by"`: the people who made the change that started the instance, as its audit
  # event records the actor (`AshEnterprise.Process.ChangedBy`): never read from the subject,
  # so it answers for a subject that names no person, such as a team or a role's privilege.
  # A change the platform made names nobody. When the event says nothing of who acted, the
  # person who made the change is unknown and could be anyone, so everyone a candidate clause
  # can resolve to in the tenant is excluded: the task has nobody eligible, and a finding
  # says so (`AshEnterprise.Bpmn.Changes.RecordUnassignableFinding`).
  defp resolve_exclusion(%{"who" => "changed_by"}, ctx) do
    case AshEnterprise.Process.ChangedBy.people(ctx) do
      {:ok, ids} ->
        ids

      :unknown ->
        instance_id = get_in(ctx, [:instance, Access.key(:id)])

        Logger.warning(
          "assignment resolver: who made the change that started instance #{instance_id} " <>
            "is not recorded; excluding everyone in the tenant"
        )

        everyone(ctx)
    end
  end

  defp resolve_exclusion(%{"who" => path}, ctx) do
    case principal_from_path(path, ctx) do
      nil -> []
      id -> [id]
    end
  end

  defp resolve_exclusion(path, ctx) when is_binary(path) do
    resolve_exclusion(%{"who" => path}, ctx)
  end

  defp resolve_exclusion(spec, _ctx) do
    Logger.warning("assignment resolver: unknown exclusion #{inspect(spec)}; ignoring")
    []
  end

  # ── paths ────────────────────────────────────────────────────────────────

  # `"subject.created_by_id"`, `"instance.started_by_id"` and `"actor"` are the shapes a
  # diagram uses: the instance's `started_by_id` is the person whose write caused the event a
  # recipe started it from, which a review excludes so the granter cannot pass their own
  # change. Resolved by
  # walking the context rather than by evaluating an expression, because a candidate clause is
  # a reference to a person and not a computation -- and keeping it that way is what stops the
  # assignment vocabulary quietly becoming a second expression language.
  defp principal_from_path("actor", ctx), do: ctx |> Map.get(:actor) |> id_of()

  defp principal_from_path("subject." <> field, ctx) do
    case Map.get(ctx, :subject) do
      nil -> nil
      subject -> Map.get(subject, String.to_existing_atom(field))
    end
  rescue
    # An unknown field is a modelling error in the diagram, not a crash in the engine. It
    # resolves to nobody, and the task will have no candidate from this clause -- which is
    # visible immediately in the task list.
    ArgumentError -> nil
  end

  defp principal_from_path("instance." <> field, ctx) do
    case Map.get(ctx, :instance) do
      nil -> nil
      instance -> Map.get(instance, String.to_existing_atom(field))
    end
  rescue
    ArgumentError -> nil
  end

  defp principal_from_path(_other, _ctx), do: nil

  defp id_of(%{id: id}), do: id
  defp id_of(_), do: nil

  defp team_member_ids(nil, _ctx), do: []

  defp team_member_ids(team_id, ctx) do
    AshEnterprise.Accounts.TeamMembership
    |> Ash.Query.for_read(:read)
    |> Ash.Query.filter(team_id == ^team_id)
    |> Ash.Query.select([:user_id])
    |> Ash.read!(read_opts(ctx))
    |> Enum.map(& &1.user_id)
  end

  # Everyone a candidate clause can resolve to in the tenant: every person who holds a role
  # there, every team, and every team's members. `User` is not a tenant's, so it is not read.
  defp everyone(ctx) do
    opts = read_opts(ctx)

    holders =
      UserRole
      |> Ash.Query.for_read(:read)
      |> Ash.Query.select([:user_id])
      |> Ash.read!(opts)
      |> Enum.map(& &1.user_id)

    teams =
      AshEnterprise.Accounts.Team
      |> Ash.Query.for_read(:read)
      |> Ash.Query.select([:id])
      |> Ash.read!(opts)
      |> Enum.map(& &1.id)

    Enum.uniq(holders ++ teams ++ team_members(teams, ctx))
  end

  defp team_members([], _ctx), do: []

  defp team_members(team_ids, ctx) do
    AshEnterprise.Accounts.TeamMembership
    |> Ash.Query.for_read(:read)
    |> Ash.Query.filter(team_id in ^team_ids)
    |> Ash.Query.select([:user_id])
    |> Ash.read!(read_opts(ctx))
    |> Enum.map(& &1.user_id)
  end

  defp load_user(id, ctx) do
    User
    |> Ash.Query.for_read(:read)
    |> Ash.Query.filter(id == ^id)
    |> Ash.read_one!(read_opts(ctx))
  rescue
    e -> if ctx[:on_read_error] == :raise, do: reraise(e, __STACKTRACE__)
  end

  # Reads run as the platform's system actor: resolving *who could approve this* is not
  # something the requester is entitled to do, and running it as them would silently produce a
  # shorter candidate list for a less privileged requester -- a task nobody can claim, with no
  # error anywhere.
  # Via `EngineContext` rather than `ctx[:tenant]`: the engine does not reliably supply it, and
  # a candidate query with no tenant returns nobody -- which presents as a task nobody can
  # claim rather than as a missing tenant.
  defp read_opts(ctx), do: EngineContext.engine_opts(ctx)
end
