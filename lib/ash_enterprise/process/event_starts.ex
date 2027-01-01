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
  choice between two behaviours, and a person makes it.

  The check fails on a row that would change unless it is `:chosen`, which it lists apart.

  ## What a person can still start

  Two more kinds of subscription start nothing by themselves: a disabled one, which a person may
  enable again, and a retired one whose window is finished, whose failed events a person may
  drive again (`Subscription.startable_by_a_person/0`). Where that would start another version
  than it does today, `by_hand/0` lists it. It is information: nothing is written for it, and
  neither `apply` nor the check waits on it.

  ## What makes a second run and a rollback safe

  `apply` works each tenant out again inside its own transaction, under the lock every audited
  write in that tenant takes, and creates only (`Binding.hold_running`): a second run finds
  `:same`. `rollback/1` takes the same lock and deletes a Binding only when its whole audit
  history is the one event `apply` wrote, so a row anybody has touched since is kept.
  """

  require Ash.Query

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
  What starts only when a person acts, where it would start something other than it does today:
  each row with `:when` the act, `:enabled_again` or `:redriven`. A key `report/0` lists is
  left out, because that row settles it. Reads only.
  """
  @spec by_hand() :: [map()]
  def by_hand do
    listed = MapSet.new(report(), &{&1.tenant, &1.key})

    for {act, query} <- Subscription.startable_by_a_person(),
        row <- [query] |> read(nil) |> by_tenant(),
        differs?(row),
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

  # A Binding carries the person who made it. One a release wrote carries nobody, and the
  # release that is active says which definition it put in use.
  defp chosen_by(%Binding{bound_by_id: id}, _tenant) when is_binary(id), do: "person:#{id}"

  defp chosen_by(%Binding{target_id: target, key: key}, tenant) do
    manifests = Execution.active_release_manifests!(authorize?: false, tenant: tenant)

    Enum.find_value(manifests, fn manifest ->
      case Entries.find(manifest.entries, :process, key) do
        %{"annotations" => %{"id" => ^target}} -> "release:#{manifest.key}"
        _other -> nil
      end
    end)
  end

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
  defp keys(_subscription), do: []

  # The engine reads the output called `process_key`. Only a document that is one decision
  # table can be read without an event; its entries must be plain strings, since an expression
  # can answer any key.
  defp named_processes(%{"decisions" => decisions}) when map_size(decisions) == 1 do
    [decision] = Map.values(decisions)
    table_processes(decision)
  end

  defp named_processes(_graph), do: :error

  defp table_processes(%{"logic" => "decisionTable"} = decision) do
    outputs = decision["outputs"]

    case Enum.find_index(outputs, &names_process?(&1, decision, outputs)) do
      nil ->
        {:ok, []}

      index ->
        default = Enum.at(outputs, index)["default_output_entry"]
        entries = Enum.map(decision["rules"], &Enum.at(&1["output_entries"], index))
        literals(List.wrap(default) ++ entries)
    end
  end

  defp table_processes(_expression), do: :error

  # A table with one output answers a bare value, which takes the decision's name whatever the
  # output is called (`DecisionResolver`).
  defp names_process?(_output, decision, [_only]), do: decision["name"] == "process_key"
  defp names_process?(output, _decision, _outputs), do: output["name"] == "process_key"

  defp literals(entries) do
    Enum.reduce_while(entries, {:ok, []}, fn entry, {:ok, keys} ->
      case literal(entry) do
        {:ok, key} -> {:cont, {:ok, keys ++ List.wrap(key)}}
        :error -> {:halt, :error}
      end
    end)
  end

  defp literal("null"), do: {:ok, nil}

  defp literal(entry) when is_binary(entry) do
    case Regex.run(~r/\A"([^"\\]+)"\z/, String.trim(entry)) do
      [_all, key] -> {:ok, key}
      nil -> :error
    end
  end

  defp literal(_missing), do: :error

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
      - records a Binding for the tenant and key, naming the published version it should run
        (the tenant's own or the platform's) and who chose it (`bound_by_id`); or
      - disables the subscription, where the process should not start.
    An undetermined route has no key to bind: disable it, or publish its decision as one table
    whose process_key entries are plain strings.\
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
      if(row.chosen_by, do: " chosen_by=#{row.chosen_by}", else: "")
  end

  defp version(nil), do: "nothing"
  defp version(definition), do: "v#{definition.version}(#{definition.id})"

  @doc "What starts only when a person acts, as lines. None when there is none."
  @spec by_hand_lines([map()]) :: [String.t()]
  def by_hand_lines([]), do: []

  def by_hand_lines(rows) do
    [
      "For information, nothing waits on these. They start nothing by themselves, and would " <>
        "start another version than today if a person acts:"
      | Enum.map(rows, &"#{act(&1.when)}: #{line(&1)}")
    ]
  end

  defp act(:enabled_again), do: "if its subscription is enabled again"
  defp act(:redriven), do: "if its failed events are driven again"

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
