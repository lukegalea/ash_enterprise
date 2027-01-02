defmodule AshEnterprise.Process.EventStarts do
  @moduledoc """
  Holds every tenant at the process versions its events start, before the engine begins to ask
  `AshEnterprise.Process.DefinitionLoader` which version that is.

  Written against `ash_bpmn` before `b674aff`, where an event started the latest version the
  tenant itself published and nothing else was asked. Run it before deploying a build that pins
  that commit or a later one: "now" and "today" below mean the engine before it. An engine that
  asks the loader gets the tenant's `Process.Binding`, or without one the
  platform's baseline. A tenant that published its own copy and has no Binding would change
  process at that upgrade, with nobody having chosen it. This is the one-time step before it:

      bin/ash_enterprise eval "AshEnterprise.Release.bind_event_starts()"                # report, writes nothing
      bin/ash_enterprise eval "AshEnterprise.Release.bind_event_starts(apply: true)"     # write the Bindings
      bin/ash_enterprise eval "AshEnterprise.Release.check_event_starts()"               # compare, exits 1 on a difference
      bin/ash_enterprise eval 'AshEnterprise.Release.rollback_event_starts(["<id>"])'    # delete what apply wrote

  or `mix ash_enterprise.bpmn.event_starts` where Mix exists. The order of a deploy with it is in
  `docs/runbooks/event-start-versions.md`. Stop the application before
  `apply` and start the new version after `check`, so no tenant publishes in between.

  ## What is looked at

  Every process key an enabled message subscription starts (`Subscription.starting/0`), in the
  tenant that holds it. A decision route's keys are read from the table it would evaluate now.
  A key no event starts is left out: a Binding would change what its starts by key run.

  | Class | Meaning | `apply` |
  |---|---|---|
  | `:bind` | own copy, no Binding, and no platform copy or one with the same content | writes the Binding |
  | `:same` | events would run the same definition | nothing |
  | `:chosen` | a person or an active release chose another definition: events will change to it | reports it, never overwrites |
  | `:binding_differs` | a Binding names another definition and nothing says who chose it | reports it, never overwrites |
  | `:nothing_published` | nobody published the key, so nothing starts before or after | reports it |
  | `:platform_differs` | own copy, no Binding, a platform copy with other content | refuses |
  | `:no_own_copy` | the tenant published nothing under the key, and the platform did | refuses |
  | `:undetermined` | a decision route whose processes cannot be read from its table | refuses |

  One row of the last three refuses the whole `apply` before anything is written: each is a
  choice between two behaviours, and a person makes it. `choose/3` records it.

  A decision is read only where the reading is certain: one table, a hit policy that answers
  one rule, and entries that are plain values. Anything else could name a process at run time
  that is not in this report, so it is `:undetermined` and never left out.

  The check fails on a row that would change unless it is `:chosen`, which it lists apart.

  ## What a person can still start

  Some subscriptions start nothing until a person enables one, publishes a draft or drives
  failed events again (`Subscription.startable_by_a_person/0`). `by_hand/0` lists those that
  would then start another version than today, those of which that cannot be told, and those
  whose own copy nothing holds, which the platform's next publish would replace. It is
  information: nothing is written for it, and neither `apply` nor the check waits on it.

  ## What makes a second run and a rollback safe

  `apply` works each tenant out again inside its own transaction, under the lock every audited
  write in that tenant takes, and creates only (`Binding.hold_running`): a second run finds
  `:same`. `rollback/1` takes the same lock and deletes a Binding only when its whole audit
  history is the one event `apply` wrote, so a row anybody has touched since is kept.
  """

  require Ash.Query

  alias AshDecisions.Feel
  alias AshEnterprise.Accounts.{BusinessUnit, User}
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Bpmn.{Definition, Subscription}
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Release.Entries
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Process.{Binding, Resolver}
  alias AshEnterprise.Repo.AdvisoryLock

  @undecided [:platform_differs, :no_own_copy, :undetermined]

  @type row :: %{
          tenant: Ash.UUID.t(),
          key: String.t() | nil,
          subscriptions: [String.t()],
          class: atom(),
          runs: struct() | nil,
          would_run: struct() | nil,
          chosen_by: String.t() | nil
        }

  @type written :: %{id: Ash.UUID.t(), tenant: Ash.UUID.t(), key: String.t(), version: integer()}

  @doc "What events start now and would start once the loader is asked. Reads only."
  @spec report() :: [row()]
  def report, do: nil |> starting() |> by_tenant()

  @doc """
  What starts only when a person acts, where that is not shown to stay the version it is today:
  each row with `:when` the act, as `Subscription.startable_by_a_person/0` names it. A `:bind`
  row that differs in nothing yet is one of them, since a platform copy published before the
  act would be what starts. A key `report/0` lists is left out, because that row settles it.
  Reads only.
  """
  @spec by_hand() :: [map()]
  def by_hand do
    listed = MapSet.new(report(), &{&1.tenant, &1.key})

    for {act, query} <- Subscription.startable_by_a_person(),
        row <- [query] |> read(nil) |> by_tenant(),
        differs?(row) or row.class == :bind,
        is_nil(row.key) or {row.tenant, row.key} not in listed,
        do: Map.put(row, :when, act)
  end

  @doc """
  Writes a Binding for every `:bind` row, one transaction per tenant. `on_written` gets what a
  tenant got as soon as it is committed, so an operator has the ids even if the run dies later.

  `{:refused, rows}` when a row is undecided, with nothing written. A tenant that fails or has
  changed since stops the run: `{:stopped, written, tenant, reason}` still lists what the
  tenants before it got, which is what a rollback needs.
  """
  @spec apply(([written()] -> any())) ::
          {:ok, [written()]}
          | {:refused, [row()]}
          | {:stopped, [written()], Ash.UUID.t(), term()}
  def apply(on_written \\ fn _written -> :ok end) do
    rows = report()

    case undecided(rows) do
      [] ->
        rows |> to_bind() |> Enum.map(& &1.tenant) |> Enum.uniq() |> apply_each([], on_written)

      undecided ->
        {:refused, undecided}
    end
  end

  @doc """
  Records that `person` chose the published process version `definition_id` for `tenant`: what
  settles a `:platform_differs` or `:no_own_copy` row. The version is the tenant's own or the
  platform's. It replaces the Binding the key has, and starts by key run it at once.
  """
  @spec choose(Ash.UUID.t(), Ash.UUID.t(), Ash.UUID.t()) :: {:ok, struct()} | {:error, String.t()}
  def choose(tenant, definition_id, person) do
    case Enum.reject([tenant, definition_id, person], &match?({:ok, _uuid}, Ecto.UUID.cast(&1))) do
      [] -> record_choice(tenant, definition_id, person)
      [typo | _] -> {:error, "#{inspect(typo)} is not an id"}
    end
  end

  defp record_choice(tenant, definition_id, person) do
    opts = [actor: SystemActor.migration(), tenant: tenant]

    # Wrapped, as in `delete/1`, so a reason stays the text it is.
    {:ok, {:answer, answer}} =
      Ash.transact(Binding, fn ->
        AdvisoryLock.xact_lock_audit_log!(Binding, tenant)

        with {:ok, definition} <- published(definition_id, tenant),
             :ok <- active_in(person, tenant) do
          {:answer, {:ok, definition |> choice(tenant, person) |> Binding.bind!(opts)}}
        else
          {:error, _reason} = refused -> {:answer, refused}
        end
      end)

    answer
  end

  defp choice(definition, tenant, person) do
    %{
      kind: :process,
      key: definition.key,
      source: if(definition.organization_id == tenant, do: :tenant, else: :platform),
      target_id: definition.id,
      bound_version: definition.version,
      bound_by_id: person
    }
  end

  defp published(id, tenant) do
    case Resolver.definition(:process, id, tenant) do
      {:ok, %{status: :published} = definition} -> {:ok, definition}
      _other -> {:error, "no published process version of the tenant or the platform has this id"}
    end
  end

  # A person carries no tenant of their own: the unit they are placed in does.
  defp active_in(person, tenant) do
    User
    |> Ash.Query.for_read(:read, %{}, actor: SystemActor.migration())
    |> Ash.Query.filter(
      id == ^person and lifecycle_status == :active and
        exists(BusinessUnit, id == parent(owning_business_unit_id) and organization_id == ^tenant)
    )
    |> Ash.exists?()
    |> if(do: :ok, else: {:error, "no active person of the tenant has this id"})
  end

  @doc """
  The rows where an event would start something other than it does now. Reads only, and is
  separate from `apply/1` so it says what is true rather than what was intended.

  A route that cannot be determined is a difference: nothing shows it is none.
  """
  @spec differences() :: [row()]
  def differences, do: Enum.filter(report(), &differs?/1)

  @doc "The differences nobody is known to have chosen: what the check fails on."
  @spec unexplained([row()]) :: [row()]
  def unexplained(rows), do: Enum.reject(rows, &(&1.class == :chosen))

  @doc """
  The rows where the organization published the process itself, has no Binding, and its events
  would start another definition: once the engine asks the loader, the platform's. What
  `AshEnterprise.Process.EventStartCheck` logs at every boot after the upgrade.
  """
  @spec replaced([row()]) :: [row()]
  def replaced(rows),
    do: Enum.filter(rows, &(&1.class in [:bind, :platform_differs] and differs?(&1)))

  @doc """
  The rows where a Binding names another definition than the organization's newest, and neither
  a person nor an active release is known to have chosen it. The same check logs them, apart.
  """
  @spec held_by_nobody([row()]) :: [row()]
  def held_by_nobody(rows),
    do: Enum.filter(rows, &(&1.class == :binding_differs and differs?(&1)))

  defp differs?(row), do: row.class == :undetermined or id(row.runs) != id(row.would_run)

  @doc """
  Deletes the Bindings with these ids that `apply/1` wrote and nobody has changed since, each
  in its own transaction. The rest are kept, with the reason.
  """
  @spec rollback([Ash.UUID.t()]) :: %{
          deleted: [Ash.UUID.t()],
          kept: [{Ash.UUID.t(), String.t()}]
        }
  def rollback(ids) do
    results = Enum.map(Enum.uniq(ids), &{&1, delete(&1)})

    %{
      deleted: for({id, :ok} <- results, do: id),
      kept: for({id, {:error, reason}} <- results, do: {id, reason})
    }
  end

  @doc "The rows `apply/1` refuses over."
  @spec undecided([row()]) :: [row()]
  def undecided(rows), do: Enum.filter(rows, &(&1.class in @undecided))

  @doc "The rows `apply/1` writes."
  @spec to_bind([row()]) :: [row()]
  def to_bind(rows), do: Enum.filter(rows, &(&1.class == :bind))

  ## Writing

  defp apply_each([], written, _on_written), do: {:ok, written}

  defp apply_each([tenant | rest], written, on_written) do
    case apply_tenant(tenant) do
      {:ok, {:written, new}} ->
        on_written.(new)
        apply_each(rest, written ++ new, on_written)

      {:ok, {:undecided, _rows} = reason} ->
        {:stopped, written, tenant, reason}

      {:error, reason} ->
        {:stopped, written, tenant, reason}
    end
  end

  # Worked out again under the lock: a version published since the report is the one that runs.
  defp apply_tenant(tenant) do
    Ash.transact(Binding, fn ->
      AdvisoryLock.xact_lock_audit_log!(Binding, tenant)
      rows = rows(tenant, starting(tenant))

      case undecided(rows) do
        [] -> {:written, rows |> to_bind() |> Enum.map(&hold!/1)}
        changed -> {:undecided, changed}
      end
    end)
  rescue
    e -> {:error, e}
  end

  defp hold!(row) do
    binding =
      Binding.hold_running!(row.runs.id, actor: SystemActor.migration(), tenant: row.tenant)

    %{id: binding.id, tenant: row.tenant, key: binding.key, version: binding.bound_version}
  end

  defp delete(id) do
    with {:ok, tenant} <- tenant_of(id) do
      opts = [actor: SystemActor.migration(), tenant: tenant]

      # The answer is wrapped, so a reason to keep the row stays the text it is.
      {:ok, {:answer, answer}} =
        Ash.transact(Binding, fn ->
          AdvisoryLock.xact_lock_audit_log!(Binding, tenant)

          {:answer, unbind_untouched(id, opts)}
        end)

      answer
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp unbind_untouched(id, opts) do
    with {:ok, binding} <- fetch(id, opts),
         :ok <- untouched(id, opts),
         do: Binding.unbind!(binding, opts)
  end

  defp tenant_of(id) do
    with {:ok, _uuid} <- uuid(id),
         {:ok, binding} <- fetch(id, actor: SystemActor.migration(), tenant: nil),
         do: {:ok, binding.organization_id}
  end

  defp uuid(id) do
    with :error <- Ecto.UUID.cast(id),
         do: {:error, "it is not an id as `apply` prints them"}
  end

  defp fetch(id, opts) do
    Binding
    |> Ash.Query.for_read(:read, %{}, opts)
    |> Ash.Query.filter(id == ^id)
    |> Ash.read_one()
    |> case do
      {:ok, nil} -> {:error, "there is no such Binding"}
      {:ok, binding} -> {:ok, binding}
      {:error, error} -> {:error, Exception.message(error)}
    end
  end

  # An upsert over the row is an event on it, even one that changes no value: somebody chose
  # it again. A row with no readable history cannot be shown to be untouched either.
  defp untouched(id, opts) do
    EventLog
    |> Ash.Query.for_read(:read, %{}, opts)
    |> Ash.Query.filter(resource == ^Binding and record_id == ^id)
    |> Ash.Query.select([:action])
    |> Ash.read!()
    |> Enum.map(& &1.action)
    |> case do
      [:hold_running] -> :ok
      _other -> {:error, "it was not written by this step, or has been changed since"}
    end
  end

  ## Classifying

  defp starting(tenant), do: read(Subscription.starting(), tenant)

  defp read(queries, tenant),
    do: Enum.flat_map(queries, &Ash.read!(&1, actor: SystemActor.migration(), tenant: tenant))

  defp by_tenant(subscriptions) do
    subscriptions
    |> Enum.group_by(& &1.organization_id)
    |> Enum.sort()
    |> Enum.flat_map(fn {tenant, subscriptions} -> rows(tenant, subscriptions) end)
  end

  defp rows(tenant, subscriptions) do
    subscriptions
    |> Enum.flat_map(fn subscription -> Enum.map(keys(subscription), &{&1, subscription.key}) end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort()
    |> Enum.map(fn {key, names} ->
      key |> classify(tenant) |> Map.merge(%{tenant: tenant, subscriptions: Enum.uniq(names)})
    end)
  end

  defp classify({:undetermined, decision}, _tenant),
    do: %{
      key: nil,
      decision: decision,
      class: :undetermined,
      runs: nil,
      would_run: nil,
      chosen_by: nil
    }

  defp classify(key, tenant) do
    runs = latest(key, tenant)
    would_run = would_run(key, tenant, runs)
    binding = binding(key, tenant)
    row = %{key: key, runs: runs, would_run: would_run, chosen_by: nil}

    case class(binding, runs, would_run) do
      :binding_differs when is_struct(would_run) -> differing(row, binding, tenant)
      class -> Map.put(row, :class, class)
    end
  end

  defp differing(row, binding, tenant) do
    case chosen_by(binding, tenant) do
      nil -> Map.put(row, :class, :binding_differs)
      who -> Map.merge(row, %{class: :chosen, chosen_by: who})
    end
  end

  # The release first: one that wrote over a person's Binding without naming anybody leaves
  # that person's id on the row, and the release is what put the version in use.
  defp chosen_by(binding, tenant),
    do: release(binding, tenant) || person(binding)

  defp release(%Binding{target_id: target, key: key}, tenant) do
    manifests = Execution.active_release_manifests!(authorize?: false, tenant: tenant)

    Enum.find_value(manifests, fn manifest ->
      case Entries.find(manifest.entries, :process, key) do
        %{"annotations" => %{"id" => ^target}} -> "release:#{manifest.key}"
        _other -> nil
      end
    end)
  end

  defp person(%Binding{bound_by_id: nil}), do: nil
  defp person(%Binding{bound_by_id: id}), do: "person:#{id}"

  # Neither engine starts anything for a key with no published definition: the one before
  # records the event as `no_definition`, and the loader answers `:default`, which is the
  # tenant's own latest and so the same.
  defp class(nil, nil, nil), do: :nothing_published
  defp class(nil, nil, _would_run), do: :no_own_copy
  defp class(%Binding{}, %{id: id}, %{id: id}), do: :same
  defp class(%Binding{}, _runs, _would_run), do: :binding_differs
  defp class(nil, %{id: id} = runs, %{id: id}), do: unbound(runs)

  defp class(nil, %{content_hash: hash}, %{content_hash: hash}) when is_binary(hash), do: :bind
  defp class(nil, _runs, _would_run), do: :platform_differs

  # The platform organization's own copy is the baseline: a Binding would stop it following
  # its own next version. Anyone else's own copy is held even where nothing differs yet, so a
  # baseline published later does not take it over.
  defp unbound(%{organization_id: owner}),
    do: if(owner == Resolver.platform_tenant(), do: :same, else: :bind)

  defp latest(key, tenant) do
    case Definition.latest_published!(key, actor: SystemActor.process(), tenant: tenant) do
      [] -> nil
      [definition | _] -> definition
    end
  end

  # What `DefinitionLoader.resolve/3` answers, and what the engine does with `:default`.
  defp would_run(key, tenant, runs) do
    case AshEnterprise.Process.DefinitionLoader.resolve(Definition, key, %{tenant: tenant}) do
      {:ok, definition} -> definition
      :default -> runs
      {:error, _reason} -> nil
    end
  end

  defp binding(key, tenant) do
    Binding.by_key!(:process, key,
      actor: SystemActor.process(),
      tenant: tenant,
      not_found_error?: false
    )
  end

  defp id(nil), do: nil
  defp id(%{id: id}), do: id

  ## The keys a subscription may start

  defp keys(%{route_kind: :decision} = subscription) do
    with {:ok, definition} <-
           Resolver.resolve(:decision, subscription.decision_key, subscription.organization_id),
         {:ok, named} <- named_processes(definition.graph) do
      # The engine falls back to the subscription's own key when the table names no process,
      # which any table does for an event no rule matches.
      Enum.uniq(named ++ List.wrap(subscription.process_key))
    else
      _unreadable -> [{:undetermined, subscription.decision_key}]
    end
  end

  defp keys(%{process_key: key}) when is_binary(key), do: [key]
  defp keys(subscription), do: [{:undetermined, subscription.decision_key}]

  # What the engine reads is the answer's `process_key`, and `DecisionResolver` decides what an
  # answer is. Every clause that cannot tell says `:error`, which refuses: a process left out
  # here is one that changes with nobody told.
  defp named_processes(%{"decisions" => decisions}) when map_size(decisions) == 1 do
    [decision] = Map.values(decisions)
    table_processes(decision)
  end

  defp named_processes(_graph), do: :error

  # These answer one rule's output, or the defaults. COLLECT answers a list or an aggregate.
  defp table_processes(%{"logic" => "decisionTable", "hit_policy" => policy} = decision)
       when policy in ~w(UNIQUE ANY FIRST PRIORITY) do
    case decision["outputs"] do
      [_only] -> bare_processes(decision)
      [_, _ | _] = outputs -> column_processes(decision, Enum.map(outputs, &output_name/1))
      _none -> :error
    end
  end

  defp table_processes(_other_logic), do: :error

  # One output answers its bare value. A plain one takes the decision's name, whatever the
  # output is called; a context is passed on as it is, and may name a process itself.
  defp bare_processes(%{"name" => "process_key"} = decision), do: decision |> cells(0) |> named()

  defp bare_processes(decision) do
    if decision |> cells(0) |> Enum.all?(&match?({:ok, _plain}, plain(&1))),
      do: {:ok, []},
      else: :error
  end

  # Several outputs answer a context with their names as its keys.
  defp column_processes(decision, names) do
    case {Enum.all?(names), Enum.count(names, &(&1 == "process_key"))} do
      {true, 0} -> {:ok, []}
      {true, 1} -> decision |> cells(Enum.find_index(names, &(&1 == "process_key"))) |> named()
      _unnamed_or_twice -> :error
    end
  end

  # The engine takes the label of an output without a name.
  defp output_name(output) do
    Enum.find_value([output["name"], output["label"]], fn name ->
      if is_binary(name) and String.trim(name) != "", do: String.trim(name)
    end)
  end

  # The defaults answer only when every output has one.
  defp cells(%{"outputs" => outputs, "rules" => rules}, index) do
    defaults = Enum.map(outputs, & &1["default_output_entry"])
    default = if Enum.all?(defaults), do: [Enum.at(defaults, index)], else: []
    default ++ Enum.map(rules, &Enum.at(&1["output_entries"], index))
  end

  defp named(cells) do
    Enum.reduce_while(cells, {:ok, []}, fn cell, {:ok, keys} ->
      case plain(cell) do
        {:ok, nil} -> {:cont, {:ok, keys}}
        {:ok, key} when is_binary(key) and key != "" -> {:cont, {:ok, keys ++ [key]}}
        _another_value -> {:halt, :error}
      end
    end)
  end

  # Read by the parser the engine uses. An expression can answer anything, a context too.
  defp plain(cell) when is_binary(cell) do
    case Feel.parse(cell, cache: false) do
      {:ok, {:literal, value}}
      when is_nil(value) or is_binary(value) or is_boolean(value) or is_struct(value, Decimal) ->
        {:ok, value}

      _an_expression ->
        :error
    end
  end

  defp plain(_missing), do: :error

  ## Words

  @doc "The report as lines for an operator: one per row, then what to do about the undecided."
  @spec lines([row()]) :: [String.t()]
  def lines([]), do: ["No enabled subscription starts a process."]

  def lines(rows) do
    Enum.map(rows, &line/1) ++
      [summary(rows)] ++ if(undecided(rows) == [], do: [], else: [settle()])
  end

  defp summary(rows) do
    "#{length(rows)} looked at, #{length(to_bind(rows))} to bind, " <>
      "#{length(undecided(rows))} to be settled by a person"
  end

  defp settle do
    """
    Nothing is written while a row is to be settled. For each one, a person either
      - chooses the version to run, `runs` or `would_run` of the row, by its id:
        AshEnterprise.Release.choose_event_start("TENANT", "VERSION ID", "ID OF THE PERSON")
        Starts by key run it from then on, also before the upgrade; or
      - disables the subscription on /app/triggers, where the process should not start.
    An undetermined route has no key to choose for: disable it, or publish its decision as one
    table, not COLLECT, whose process_key entries are plain strings.\
    """
  end

  defp line(%{class: :undetermined} = row) do
    "undetermined tenant=#{row.tenant} decision=#{row.decision} " <>
      "subscriptions=#{Enum.join(row.subscriptions, ",")}"
  end

  defp line(row) do
    "#{row.class} tenant=#{row.tenant} process=#{row.key} " <>
      "subscriptions=#{Enum.join(row.subscriptions, ",")} " <>
      "runs=#{version(row.runs)} would_run=#{version(row.would_run)}" <>
      if(row.chosen_by, do: " chosen_by=#{row.chosen_by}", else: "") <>
      if(goes_back?(row), do: " goes_back_to_an_older_version_of_its_own", else: "")
  end

  defp goes_back?(%{runs: %{} = runs, would_run: %{} = next}),
    do: runs.organization_id == next.organization_id and next.version < runs.version

  defp goes_back?(_row), do: false

  defp version(nil), do: "nothing"
  defp version(definition), do: "v#{definition.version}(#{definition.id})"

  @doc "What starts only when a person acts, as lines. None when there is none."
  @spec by_hand_lines([map()]) :: [String.t()]
  def by_hand_lines([]), do: []

  def by_hand_lines(rows) do
    [
      "For information, nothing waits on these. They start nothing until a person acts:"
      | Enum.map(rows, &"if #{act(&1.when)}, #{outcome(&1)}: #{line(&1)}")
    ]
  end

  defp act(:enabled_again), do: "its subscription is enabled again"
  defp act(:enabled_and_redriven), do: "its subscription is enabled and its failed events driven"
  defp act(:published), do: "its draft subscription is published"
  defp act(:redriven), do: "its failed events are driven again"

  defp outcome(%{class: :undetermined}), do: "which version starts cannot be told"

  defp outcome(row) do
    if differs?(row),
      do: "another version than today starts",
      else: "today's version starts, until the platform publishes one"
  end

  @doc "How `apply/1` ended, as lines. What it wrote is `written_lines/1`."
  @spec apply_lines(tuple()) :: [String.t()]
  def apply_lines({:ok, []}), do: ["Nothing to write."]

  def apply_lines({:ok, written}) do
    [
      "#{length(written)} written. From here on these keep the version written: one published " <>
        "later starts nothing until a person puts it in use on /app/versions."
    ]
  end

  def apply_lines({:refused, rows}), do: ["Refused. Nothing was written." | lines(rows)]

  def apply_lines({:stopped, written, tenant, reason}) do
    [
      "Stopped at tenant=#{tenant}, which got nothing: #{describe(reason)}",
      "#{length(written)} written before it, and kept."
    ]
  end

  @doc "What `choose/3` did, as a line."
  @spec chosen_line({:ok, struct()} | {:error, String.t()}) :: String.t()
  def chosen_line({:error, reason}), do: "Nothing was written: #{reason}."

  def chosen_line({:ok, binding}) do
    "chosen #{binding.id} tenant=#{binding.organization_id} process=#{binding.key} " <>
      "version=#{binding.bound_version} by=person:#{binding.bound_by_id}"
  end

  @doc "What a tenant got, one line each. They carry the ids a rollback takes."
  @spec written_lines([written()]) :: [String.t()]
  def written_lines(written) do
    Enum.map(
      written,
      &"written #{&1.id} tenant=#{&1.tenant} process=#{&1.key} version=#{&1.version}"
    )
  end

  defp describe({:undecided, rows}), do: Enum.join(["it has changed since" | lines(rows)], "\n")
  defp describe(%{__exception__: true} = e), do: Exception.message(e)
  defp describe(reason), do: inspect(reason)

  @doc "The differences as lines; one line saying there are none when there are none."
  @spec difference_lines([row()]) :: [String.t()]
  def difference_lines(rows) do
    unexplained = unexplained(rows)

    case {unexplained, rows -- unexplained} do
      {[], []} ->
        ["Every event start keeps its version."]

      {[], chosen} ->
        ["Every event start keeps its version but the chosen ones." | chosen_lines(chosen)]

      {unexplained, chosen} ->
        ["These event starts would change:" | Enum.map(unexplained, &line/1)] ++
          chosen_lines(chosen)
    end
  end

  defp chosen_lines([]), do: []

  defp chosen_lines(chosen),
    do: ["Chosen by a person or a release, will change:" | Enum.map(chosen, &line/1)]

  @doc "What `rollback/1` did, as lines."
  @spec rollback_lines(map()) :: [String.t()]
  def rollback_lines(%{deleted: deleted, kept: kept}) do
    Enum.map(deleted, &"deleted #{&1}") ++
      Enum.map(kept, fn {id, reason} -> "kept #{id}: #{reason}" end)
  end
end
