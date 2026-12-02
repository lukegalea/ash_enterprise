defmodule AshEnterprise.Security.ActorContext do
  @moduledoc """
  Everything the policy engine needs about an actor, resolved **once** and carried
  on the actor for the rest of the request.

  ## Why this exists

  Evaluated naively, each of the three grant paths wants a query: "which teams am
  I in?", "what is my business unit's subtree?", "which roles do I hold and at what
  depth?", "what has been shared with me?". Run per policy check, per row, that is
  ruinous — and policy checks run on every read of every resource.

  So the rule in this codebase is absolute: **a policy check never queries.** It
  reads precomputed sets from this struct and does set membership. Building the
  struct costs about five queries per request no matter how many roles, teams or
  business units are involved; without it the cost scales with rows returned.

  Dataverse arrives at the same conclusion from the other direction — its docs
  warn that sharing is "less performant" and recommend capping hierarchy security
  at ~50 users under a manager. We precompute rather than cap.

  ## The shape of a grant

  The useful precomputed form is, per `(resource, verb)`:

      %Grant{
        global?: false,              # authorize everything
        basic?: true,                # records I own, or my teams own
        business_unit_ids: MapSet    # local units + expanded deep subtrees
      }

  Collapsing `:local` and `:deep` into one id set at build time is the key move.
  `:local` contributes one business unit; `:deep` contributes a whole subtree; by
  the time a check runs, both are just "is the record's owning business unit in
  this set?" — one `MapSet.member?/2`, or one `IN (...)` when pushed into SQL.

  ## Candidacy

  `task_ids` are the human tasks the actor may act on now — open tasks they
  (or one of their teams) are a candidate for, claimed tasks they hold, never
  one whose maker-checker exclusions name them — answered once by the engine's
  candidacy read. `AshEnterprise.Security.Checks.TaskCandidacy` turns them into
  a read grant on those tasks, so being asked to decide something is enough to
  see it, without a role grant and without a query in the check (ADR 0009,
  note of 2026-10-17).

  `task_instance_ids` are the process instances those tasks belong to, read
  in the same query. `AshEnterprise.Security.Checks.TaskInstance` turns them
  into a read grant on the instance and its tokens: someone asked to decide a
  step may see where that run stands (its flight view), and nothing about
  any other run.

  Two bounds keep the list small. Someone whose roles already read every task
  (a `:global` read on `HumanTask`, as Administrators hold) gets none: the role
  grant reaches every task and act the list would, so it is not loaded. For
  everyone else it holds at most 1,000 tasks, oldest first; a person
  candidate on more than that (a role candidate on a large import's review
  queue) sees the oldest on the board, and a warning is logged. The bound
  limits what they *read* through candidacy, not what they may decide: the
  engine checks candidacy itself when they act, and the steward queue decides
  a candidate without reading its task.

  ## Feature flags

  `flags` are the declared feature flags on for this person in this tenant
  (ADR 0072): the tenant's `AshEnterprise.Flags.Flag` rows, read in one query and
  resolved against the user, their teams, their business unit and its ancestors,
  and a stable percentage bucket (`AshEnterprise.Flags.Targeting`). The unit's
  ancestors cost one more query, and only while some row targets a business
  unit. `AshEnterprise.Flags.enabled?/2` reads the set; no flag is ever read by a
  policy check, since a flag says whether a code path is offered and not who may
  use it.

  ## Automation principals

  An automation principal (ADR 0043, `AshEnterprise.Platform.AutomationPrincipal`) has
  a context of its own, built by `build_automation/2` from its role rows
  (`AshEnterprise.Security.AutomationRole`) exactly as a person's is from theirs, and
  never a system context: no bypass. It runs work a person asked for on
  `intersect/2` of the two, so it can do only what both allow. `automation` names the
  principal on such a context; every grant path for people alone (self-service) reads
  it and contributes nothing.

  ## Usage

  Built by `AshEnterpriseWeb.Plugs.LoadActorContext` for web requests, and by
  `for_actor/2` anywhere else (Oban jobs, MCP tool calls, tests). Attaching it to
  the actor means `Ash.read(Resource, actor: actor)` needs no extra plumbing.
  """

  require Ash.Query

  alias AshEnterprise.Security.AccessRight

  # The most candidate tasks a context carries (see "Candidacy").
  @max_task_ids 1_000

  defmodule Grant do
    @moduledoc "Precomputed reach for one `(resource, verb)` pair."
    defstruct global?: false, basic?: false, business_unit_ids: MapSet.new()

    @type t :: %__MODULE__{
            global?: boolean(),
            basic?: boolean(),
            business_unit_ids: MapSet.t(Ash.UUID.t())
          }
  end

  defstruct [
    :user_id,
    :organization_id,
    :business_unit_id,
    team_ids: [],
    principal_ids: [],
    role_ids: [],
    task_ids: [],
    task_instance_ids: [],
    grants: %{},
    shared: %{},
    hierarchy: nil,
    flags: MapSet.new(),
    system?: false,
    automation: nil
  ]

  @type t :: %__MODULE__{
          user_id: Ash.UUID.t() | nil,
          organization_id: Ash.UUID.t() | nil,
          business_unit_id: Ash.UUID.t() | nil,
          team_ids: [Ash.UUID.t()],
          principal_ids: [Ash.UUID.t()],
          role_ids: [Ash.UUID.t()],
          task_ids: [Ash.UUID.t()],
          task_instance_ids: [Ash.UUID.t()],
          grants: %{{String.t(), atom()} => Grant.t()},
          shared: %{{String.t(), atom()} => MapSet.t(Ash.UUID.t())},
          hierarchy: AshEnterprise.Security.Hierarchy.t() | nil,
          flags: MapSet.t(String.t()),
          system?: boolean(),
          automation: atom() | nil
        }

  @typedoc """
  An actor with its context attached (`attach/2`): the user struct plus one key the
  struct does not declare, so it is no longer that resource's `t()`.
  """
  @type actor :: %{required(:__ash_enterprise_context__) => t(), optional(atom()) => term()}

  @doc """
  A context granting everything, for non-human actors.

  System actors bypass the role model entirely rather than being given a
  superuser role. A role would show up in the admin UI as something an
  administrator could edit or revoke, and revoking it would break background
  processing in a way that looks like a permissions bug.

  Every write still records *which* system actor was responsible — see
  `AshEnterprise.Platform.SystemActor`.
  """
  def system(organization_id \\ nil) do
    %__MODULE__{system?: true, organization_id: organization_id}
  end

  @doc """
  Builds the context for a user.

  Idempotent and cheap to call twice: if the actor already carries a context,
  it is returned as-is.
  """
  def for_actor(actor, opts \\ [])

  def for_actor(%__MODULE__{} = context, _opts), do: context

  # ADR 0043: `ai` is an attribution label with no authority of its own. It
  # resolves to an empty context — no roles, no grants — so every policy check
  # fails closed. Model-driven work runs as the requesting human or as an
  # automation principal whose authority comes from grant rows.
  def for_actor(%AshEnterprise.Platform.SystemActor{name: :ai}, _opts), do: %__MODULE__{}
  def for_actor(%AshEnterprise.Platform.SystemActor{}, opts), do: system(opts[:tenant])

  # ADR 0043: an automation principal's authority is the context built for it from
  # grant rows when its work is claimed (`AshEnterprise.Execution.Identity`), attached
  # to it. One that arrives without one has no authority at all; nothing here builds
  # one on the fly or falls back to a person's or the system's.
  def for_actor(
        %AshEnterprise.Platform.AutomationPrincipal{
          __ash_enterprise_context__: %__MODULE__{} = c
        },
        _opts
      ),
      do: c

  def for_actor(%AshEnterprise.Platform.AutomationPrincipal{name: name}, _opts),
    do: %__MODULE__{automation: name}

  def for_actor(nil, _opts), do: %__MODULE__{}

  def for_actor(%{__struct__: _} = user, opts) do
    case Map.get(user, :__ash_enterprise_context__) do
      %__MODULE__{} = context -> context
      _ -> build(user, opts)
    end
  end

  def for_actor(_other, _opts), do: %__MODULE__{}

  @doc """
  Resolves an actor's full authorization context. Roughly five queries,
  independent of how many roles or business units are involved.

  A person who resolves to no tenant (no business unit, and none passed in
  `opts[:tenant]`) gets a context with no tenant and no grants, and nothing is
  read for it. Their roles, teams, shares and tasks are rows of some tenant, and
  a read with no tenant spans every tenant (`global? true` accepts it), so
  reading them would hand this person whatever any tenant had granted them.
  """
  def build(user, opts \\ []) do
    user_id = Map.get(user, :id)
    business_unit_id = Map.get(user, :owning_business_unit_id)

    case opts[:tenant] || Map.get(user, :organization_id) || tenant_of(business_unit_id) do
      nil -> no_tenant(user_id, business_unit_id)
      tenant -> build_in(user, user_id, business_unit_id, tenant, opts)
    end
  end

  # Who the person is, and nothing they may do: every grant path is a tenant's
  # rows, and there is no tenant to read them in. `ForeignTenant` refuses this
  # context on every tenant-scoped call that names a tenant.
  defp no_tenant(user_id, business_unit_id) do
    %__MODULE__{
      user_id: user_id,
      business_unit_id: business_unit_id,
      principal_ids: Enum.reject([user_id], &is_nil/1)
    }
  end

  defp build_in(user, user_id, business_unit_id, tenant, opts) do
    team_ids = load_team_ids(user_id, tenant)
    principal_ids = [user_id | team_ids] |> Enum.reject(&is_nil/1)

    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    role_assignments = load_role_assignments(user_id, team_ids, tenant, now)
    grants = build_grants(role_assignments, tenant)
    shared = load_shared(principal_ids, tenant)

    tasks =
      if reads_every_task?(grants), do: [], else: load_tasks(user_id, team_ids, tenant)

    %__MODULE__{
      user_id: user_id,
      organization_id: tenant,
      business_unit_id: business_unit_id,
      team_ids: team_ids,
      principal_ids: principal_ids,
      # The roles in force for the person, directly or through a team: what a grant
      # path that names roles reads (`AshEnterprise.Studio.Checks.SurfaceAudience`).
      role_ids: role_assignments |> Enum.map(&elem(&1, 0)) |> Enum.uniq(),
      task_ids: Enum.map(tasks, & &1.id),
      task_instance_ids:
        tasks |> Enum.map(& &1.instance_id) |> Enum.reject(&is_nil/1) |> Enum.uniq(),
      grants: grants,
      shared: shared,
      # Costs nothing when hierarchy security is disabled (the default): resolve/2
      # returns an empty struct without querying.
      hierarchy: AshEnterprise.Security.Hierarchy.resolve(user, tenant),
      flags: load_flags(user_id, team_ids, business_unit_id, tenant),
      system?: false
    }
  end

  @doc """
  Builds the context of the automation principal `name` in `tenant`, from its role
  rows (`AshEnterprise.Security.AutomationRole`), the way `build/2` builds a person's
  from theirs. It has no user, teams, shares, candidacy or hierarchy, and is never a
  system context. With no rows it grants nothing. Without a tenant it grants nothing:
  a principal's roles are a tenant's decision.
  """
  @spec build_automation(atom(), Ash.UUID.t() | nil) :: t()
  def build_automation(name, nil) when is_atom(name), do: %__MODULE__{automation: name}

  def build_automation(name, tenant) when is_atom(name) do
    assignments =
      AshEnterprise.Security.AutomationRole
      |> Ash.Query.filter(principal == ^name)
      |> Ash.Query.select([:role_id, :scoping_business_unit_id])
      |> read_all(tenant)
      |> Enum.map(&{&1.role_id, &1.scoping_business_unit_id})

    %__MODULE__{
      automation: name,
      organization_id: tenant,
      grants: build_grants(assignments, tenant)
    }
  end

  @doc """
  The context for an automation principal acting for a person: only what **both** the
  person's context and the principal's allow (ADR 0043).

  Per `(resource, verb)`, where one side reaches every record (`:global`), the other
  side's reach is the answer; otherwise the business units both reach, and the
  records the person owns only when both hold `:basic`. A principal's `:basic` grant
  is read relative to the person it acts for, as a person's is relative to
  themselves. A record shared with the person stays reachable only where the
  principal's grant on it is `:global`. Where the two reach a record by different
  routes (the person by ownership, the principal by business unit) the record is
  left out: the result may refuse something both would allow, never the reverse.

  The principal is never a task candidate and has no reporting chain, so the result
  has neither. It keeps the person's identity (user, teams, business unit), which is
  what ownership is measured against, and their feature flags, since the work is
  theirs, and names the principal in `automation`.

  Contexts for different tenants intersect to nothing.
  """
  @spec intersect(t(), t()) :: t()
  def intersect(%__MODULE__{} = person, %__MODULE__{automation: name} = automation)
      when not is_nil(name) do
    if person.system? or automation.system? or
         person.organization_id != automation.organization_id do
      %__MODULE__{automation: name}
    else
      %__MODULE__{
        user_id: person.user_id,
        organization_id: person.organization_id,
        business_unit_id: person.business_unit_id,
        team_ids: person.team_ids,
        principal_ids: person.principal_ids,
        grants: intersect_grants(person.grants, automation.grants),
        shared: shared_under(person.shared, automation.grants),
        flags: person.flags,
        automation: name
      }
    end
  end

  defp intersect_grants(a, b) do
    for {key, ga} <- a,
        gb = Map.get(b, key),
        gb != nil,
        grant = both(ga, gb),
        reach?(grant),
        into: %{},
        do: {key, grant}
  end

  defp both(%Grant{global?: true}, other), do: other
  defp both(other, %Grant{global?: true}), do: other

  defp both(a, b) do
    %Grant{
      basic?: a.basic? and b.basic?,
      business_unit_ids: MapSet.intersection(a.business_unit_ids, b.business_unit_ids)
    }
  end

  defp reach?(%Grant{global?: global, basic?: basic, business_unit_ids: ids}),
    do: global or basic or MapSet.size(ids) > 0

  defp shared_under(shared, grants) do
    for {key, ids} <- shared,
        match?(%Grant{global?: true}, Map.get(grants, key)),
        into: %{},
        do: {key, ids}
  end

  @doc "The precomputed grant for a `(resource, verb)`, or an empty grant."
  def grant(%__MODULE__{} = context, resource, verb) do
    Map.get(context.grants, {resource_name(resource), verb}, %Grant{})
  end

  @doc """
  Record ids of `resource` explicitly shared with this actor, granting `verb`.

  Returns a list because it is destined for an `IN (...)` filter. Sharing is
  meant to be exceptional; if this list is routinely large, the access should be
  a role, not a pile of shares.
  """
  def shared_record_ids(%__MODULE__{} = context, resource, verb) do
    context.shared
    |> Map.get({resource_name(resource), verb}, MapSet.new())
    |> MapSet.to_list()
  end

  @doc """
  The tenant an actor belongs to, without querying.

  Call this rather than reaching for `actor.organization_id`. Not every actor
  resource *has* that attribute — `User` is `tenant?: false`, because a user is
  scoped by the business unit that owns them rather than carrying the tenant
  directly — so the plain field access raises `KeyError` on exactly the actor type
  most code holds. The resolved context, attached once per request by
  `AshEnterpriseWeb.Plugs.LoadActorContext`, already knows the answer.
  """
  def tenant(actor), do: for_actor(actor).organization_id

  @doc "Attaches a context to a user struct so it travels as the actor."
  @spec attach(map(), t()) :: actor()
  def attach(user, %__MODULE__{} = context) do
    Map.put(user, :__ash_enterprise_context__, context)
  end

  defp resource_name(resource) when is_atom(resource), do: inspect(resource)
  defp resource_name(resource) when is_binary(resource), do: resource

  # --- loading ----------------------------------------------------------------

  # A user does not carry the tenant: `User` is `tenant?: false`, because a user
  # is scoped by the business unit that owns them. So the tenant has to be read
  # through that unit, and reaching for `user.organization_id` yields nil for
  # every user there is.
  #
  # Nil is the dangerous answer rather than a loud one. `global? true` on the
  # multitenancy block means a nil tenant is *accepted*: reads silently span every
  # tenant, and creates insert a null discriminator until a not-null constraint
  # happens to catch them. One query per request, resolved once here, is what
  # stops that.
  defp tenant_of(nil), do: nil

  defp tenant_of(business_unit_id) do
    AshEnterprise.Accounts.BusinessUnit
    |> Ash.Query.filter(id == ^business_unit_id)
    |> Ash.Query.select([:organization_id])
    # No tenant to scope by -- resolving the tenant is the point of the query.
    |> Ash.read_one(authorize?: false)
    |> case do
      {:ok, %{organization_id: organization_id}} -> organization_id
      _ -> nil
    end
  end

  @doc """
  The ids of the teams `user_id` belongs to in `tenant`: one query, as
  `build/2` makes it. For callers that need a person's teams without building
  their whole context (`AshEnterprise.Process.AssignmentResolver.team_ids/2`,
  for a delegate named by id).
  """
  @spec team_ids_for(Ash.UUID.t() | nil, Ash.UUID.t() | nil) :: [Ash.UUID.t()]
  def team_ids_for(user_id, tenant), do: load_team_ids(user_id, tenant)

  defp load_team_ids(nil, _tenant), do: []

  # A deleted team is archived and keeps its memberships and role rows, so that a restore
  # brings it back whole; while it is archived it is no team of anyone's, and grants nothing.
  defp load_team_ids(user_id, tenant) do
    AshEnterprise.Accounts.TeamMembership
    |> Ash.Query.filter(user_id == ^user_id and exists(team, is_nil(archived_at)))
    |> Ash.Query.select([:team_id])
    |> read_all(tenant)
    |> Enum.map(& &1.team_id)
  end

  # Direct roles plus roles held through teams, each with the business unit the
  # grant is scoped to. One query per source rather than per role.
  defp load_role_assignments(nil, _team_ids, _tenant, _now), do: []

  # A grant counts while `valid_until` is unset or later than `now`: at the
  # instant itself it is already gone.
  defp load_role_assignments(user_id, team_ids, tenant, now) do
    direct =
      AshEnterprise.Security.UserRole
      |> Ash.Query.filter(user_id == ^user_id and (is_nil(valid_until) or valid_until > ^now))
      |> Ash.Query.select([:role_id, :scoping_business_unit_id])
      |> read_all(tenant)

    via_teams =
      if team_ids == [] do
        []
      else
        AshEnterprise.Security.TeamRole
        |> Ash.Query.filter(team_id in ^team_ids and (is_nil(valid_until) or valid_until > ^now))
        |> Ash.Query.select([:role_id, :scoping_business_unit_id])
        |> read_all(tenant)
      end

    Enum.map(direct ++ via_teams, &{&1.role_id, &1.scoping_business_unit_id})
  end

  defp build_grants([], _tenant), do: %{}

  defp build_grants(assignments, tenant) do
    role_ids = assignments |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

    role_privileges =
      AshEnterprise.Security.RolePrivilege
      |> Ash.Query.filter(role_id in ^role_ids)
      |> Ash.Query.load(:privilege)
      |> read_all(tenant)

    by_role = Enum.group_by(role_privileges, & &1.role_id)

    # Expand every :deep grant's subtree in ONE query rather than per grant.
    deep_scopes =
      for {role_id, scope_bu} <- assignments,
          rp <- Map.get(by_role, role_id, []),
          rp.depth == :deep,
          not is_nil(scope_bu),
          do: scope_bu

    subtrees = load_subtrees(Enum.uniq(deep_scopes), tenant)

    # Flattened to (role_privilege, scoping_business_unit) pairs first, so the
    # accumulation is a single reduce rather than a nested one. Same result,
    # and the union logic in apply_grant/5 stays the only thing to read.
    for {role_id, scope_bu} <- assignments,
        role_privilege <- Map.get(by_role, role_id, []),
        not is_nil(role_privilege.privilege),
        reduce: %{} do
      acc ->
        apply_grant(acc, role_privilege.privilege, role_privilege.depth, scope_bu, subtrees)
    end
  end

  defp apply_grant(acc, privilege, depth, scope_bu, subtrees) do
    key = {privilege.resource_name, privilege.access_right}
    grant = Map.get(acc, key, %Grant{})

    grant =
      case depth do
        :global ->
          %{grant | global?: true}

        :deep ->
          ids = Map.get(subtrees, scope_bu, MapSet.new())
          %{grant | business_unit_ids: MapSet.union(grant.business_unit_ids, ids)}

        :local ->
          if scope_bu do
            %{grant | business_unit_ids: MapSet.put(grant.business_unit_ids, scope_bu)}
          else
            grant
          end

        :basic ->
          %{grant | basic?: true}

        _ ->
          grant
      end

    Map.put(acc, key, grant)
  end

  defp load_subtrees([], _tenant), do: %{}

  defp load_subtrees(business_unit_ids, tenant) do
    # Resolve each root's path, then fetch every descendant of any of them in a
    # single prefix-matching query, and partition the results back by root.
    roots =
      AshEnterprise.Accounts.BusinessUnit
      |> Ash.Query.filter(id in ^business_unit_ids)
      |> Ash.Query.select([:id, :path])
      |> read_all(tenant)

    case roots do
      [] ->
        %{}

      roots ->
        prefixes = Enum.map(roots, & &1.path)

        descendants =
          AshEnterprise.Accounts.BusinessUnit
          |> Ash.Query.filter(fragment("? LIKE ANY (?)", path, ^Enum.map(prefixes, &(&1 <> "%"))))
          |> Ash.Query.select([:id, :path])
          |> read_all(tenant)

        Map.new(roots, fn root ->
          ids =
            descendants
            |> Enum.filter(&String.starts_with?(&1.path, root.path))
            |> MapSet.new(& &1.id)

          {root.id, ids}
        end)
    end
  end

  # The human tasks the actor may act on now: open tasks a candidate row names
  # them (or one of their teams) for, and claimed tasks they hold — minus any
  # task whose maker-checker exclusions name them. The engine's own candidacy
  # read (`:awaiting_actor`) answers it, so this is the same set the task
  # board lists and the engine's claim/complete/delegate checks accept, not a
  # second reading of the rows. The person is handed over as a map carrying
  # the team ids just loaded, so the resolver answers `team_ids/2` without a
  # query (and without building this context again).
  #
  # Only live tasks: a decided or cancelled task leaves the set, so it grows
  # with a person's open work, not with their history. Each task comes with
  # its instance id, which is the flight-view grant (`task_instance_ids`).
  defp load_tasks(nil, _team_ids, _tenant), do: []
  defp load_tasks(_user_id, _team_ids, nil), do: []

  defp load_tasks(user_id, team_ids, tenant) do
    tasks =
      AshEnterprise.Bpmn.HumanTask
      |> Ash.Query.for_read(:awaiting_actor, %{},
        actor: %{id: user_id, team_ids: team_ids},
        authorize?: false,
        tenant: tenant
      )
      |> Ash.Query.select([:id, :instance_id])
      # Oldest first, and one past the bound, so an overflow is seen rather
      # than guessed and the work waiting longest is what stays readable.
      |> Ash.Query.sort(inserted_at: :asc, id: :asc)
      |> Ash.Query.limit(@max_task_ids + 1)
      |> read_all(tenant)

    if length(tasks) > @max_task_ids do
      require Logger

      Logger.warning(
        "ActorContext: user #{user_id} is a candidate on more than #{@max_task_ids} " <>
          "live tasks; candidacy reads the oldest #{@max_task_ids}. A role that " <>
          "decides this many tasks wants a read grant on HumanTask."
      )

      Enum.take(tasks, @max_task_ids)
    else
      tasks
    end
  end

  # A `:global` read on tasks already reaches every task, and every task act
  # (`RoleGrant` authorizes a generic action on a global grant), so candidacy
  # would add nothing.
  defp reads_every_task?(grants) do
    case Map.get(grants, {inspect(AshEnterprise.Bpmn.HumanTask), :read}) do
      %Grant{global?: true} -> true
      _narrower -> false
    end
  end

  # The declared flags on for this person: every row of the tenant that is not off,
  # resolved here so a flag check is a set lookup. The business unit's ancestors are
  # read only when a row targets a business unit.
  defp load_flags(nil, _team_ids, _business_unit_id, _tenant), do: MapSet.new()

  defp load_flags(user_id, team_ids, business_unit_id, tenant) do
    rows =
      AshEnterprise.Flags.Flag
      |> Ash.Query.filter(state != :off)
      |> Ash.Query.select([:key, :state, :team_ids, :business_unit_ids, :user_ids, :percentage])
      |> read_all(tenant)

    unit_ids =
      if Enum.any?(rows, &AshEnterprise.Flags.Targeting.needs_units?/1),
        do: units_above(business_unit_id, tenant),
        else: MapSet.new()

    person = %{user_id: user_id, team_ids: team_ids, unit_ids: unit_ids}

    for row <- rows,
        AshEnterprise.Flags.Targeting.on?(row, person),
        into: MapSet.new(),
        do: row.key
  end

  defp units_above(nil, _tenant), do: MapSet.new()

  defp units_above(business_unit_id, tenant) do
    AshEnterprise.Accounts.BusinessUnit
    |> Ash.Query.filter(id == ^business_unit_id)
    |> Ash.Query.select([:id, :path])
    |> read_all(tenant)
    |> case do
      [%{path: path}] -> AshEnterprise.Flags.Targeting.units_on_path(path)
      _none -> MapSet.new()
    end
  end

  defp load_shared([], _tenant), do: %{}

  defp load_shared(principal_ids, tenant) do
    AshEnterprise.Security.AccessGrant
    |> Ash.Query.filter(principal_id in ^principal_ids)
    |> read_all(tenant)
    |> Enum.reduce(%{}, fn grant, acc ->
      mask = Bitwise.bor(grant.rights_mask || 0, grant.inherited_rights_mask || 0)

      mask
      |> AccessRight.from_mask()
      |> Enum.reduce(acc, fn verb, acc ->
        Map.update(
          acc,
          {grant.resource_name, verb},
          MapSet.new([grant.record_id]),
          &MapSet.put(&1, grant.record_id)
        )
      end)
    end)
  end

  # Reads here are structural: they resolve who the actor *is*, and must run
  # before any authorization decision can be made. Authorizing them would be
  # circular -- you would need a context to build the context.
  #
  # A failure degrades to "no access" rather than crashing the request, which is
  # the right direction to fail. But it is LOUD: an empty context is
  # indistinguishable from a user who genuinely has no roles, so a silently
  # swallowed error here presents as a mystifying permissions complaint from one
  # user and nothing in the logs. Log it with the query so the cause is
  # recoverable.
  defp read_all(query, tenant) do
    case Ash.read(query, authorize?: false, tenant: tenant) do
      {:ok, results} ->
        results

      {:error, error} ->
        require Logger

        Logger.error("""
        ActorContext could not resolve #{inspect(query.resource)}; the actor will \
        be treated as having no access from this source.

        #{Exception.message(error)}\
        """)

        []
    end
  end
end
