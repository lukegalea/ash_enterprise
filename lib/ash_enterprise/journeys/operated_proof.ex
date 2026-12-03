defmodule AshEnterprise.Journeys.OperatedProof do
  @moduledoc """
  What a deployment proves of an operated run of a journey, from what it recorded itself:
  each step that acts, by its audit rows, and each process task a step expects, by where the
  process stands now. Nothing the runner reports is read here: the run's window, its tenant
  and its personas are the deployment's own (`AshEnterprise.Journeys.OperatedRun`).

  ## A step that acts

  A step acts when it performs a row action (`row_action`): the surface's A2UI manifest
  names the resource and Ash action it runs, and the binding it is `on:` names the record.
  The step is proven by the rows of the central audit log (`AshEnterprise.Audit.EventLog`)
  that

    * record that action of that resource, about that record (a record the run bound, in
      its tenant), written between the run's begin and finish;
    * were written by the step's persona, the account the run bound to it.

  Each of these is a refusal, naming the step:

    * no such row;
    * such a row written by anyone else in the window: the persona's act is not the only one
      on that record, so it is not the one the step is proven by;
    * the persona's rows carry no correlation id, or more than one: a step is one operation;
    * a step's rows written before an earlier step's: the rows are out of the declared order.

  A step that submits a form is not proven here yet, and is refused, as is a row action the
  surface does not declare or one on a binding the run did not bind.

  The proof is `[{step, correlation_id}]`, in the declared order, one entry per step that
  acts: what `AshJourneys.Approval.steps_problems/4` takes as `proof:`. Two steps with one
  correlation id are refused there.

  ## A process task

  A step's `expect task:` is proven by where the process stands at finish
  (`AshEnterprise.Journeys.ProcessTasks`): the instance about the bound record, started in
  the run's window, with the task in the declared state. The deployment runs its tenant's
  trigger sweep first (`AshEnterprise.Journeys.ProcessTasks.sweep!/1`), the job its cron runs
  every minute, so a process the step's action asked for has started. What it finds is what
  the manifest's `tasks` record.

  A step that expects a record's attributes (`expect record:`) is proven by reading the bound
  record at finish.
  """

  require Ash.Query

  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Journeys.ProcessTasks

  @typedoc """
  The run as the deployment holds it: its tenant, its window on the deployment's clock, the
  record each binding names (each with its `id`) and the account of each persona.
  """
  @type run :: %{
          tenant: Ash.UUID.t(),
          begun_at: DateTime.t(),
          finished_at: DateTime.t(),
          bindings: %{String.t() => map()},
          personas: %{String.t() => Ash.UUID.t()}
        }

  @typedoc "What the deployment found: the proof, and the tasks each step's manifest records."
  @type found :: %{
          proof: [{String.t(), String.t()}],
          tasks: %{String.t() => [map()]}
        }

  @doc """
  Proves `journey` (`%{module: module, ir: ir}`, as `AshJourneys.Lock.declared/1` gives it)
  over `run`. `{:ok, found}`, or `{:error, reasons}` naming every step it could not prove.
  """
  @spec prove(%{module: module(), ir: map()}, run()) :: {:ok, found()} | {:error, [String.t()]}
  def prove(%{module: module, ir: ir}, run) do
    registry = AshJourneys.Info.surface_registry(module)

    {proven, reasons} =
      Enum.reduce(ir["steps"], {[], []}, fn step, {proven, reasons} ->
        case prove_step(step, registry, run) do
          :none -> {proven, reasons}
          {:ok, entry} -> {proven ++ [entry], reasons}
          {:error, step_reasons} -> {proven, reasons ++ step_reasons}
        end
      end)

    reasons = reasons ++ order(proven)
    {tasks, task_reasons} = tasks(ir, run)
    record_reasons = records(ir, run)

    case reasons ++ task_reasons ++ record_reasons do
      [] ->
        {:ok, %{proof: Enum.map(proven, &{&1.step, &1.correlation_id}), tasks: tasks}}

      reasons ->
        {:error, reasons}
    end
  end

  # --- What a step does -------------------------------------------------------------

  defp prove_step(step, registry, run) do
    case acts(step, registry, run) do
      {:ok, []} -> :none
      {:ok, acts} -> rows(step, acts, run)
      {:error, reasons} -> {:error, reasons}
    end
  end

  defp acts(step, registry, run) do
    step["body"]
    |> Enum.filter(&(&1["type"] in ["row_action", "submit"]))
    |> Enum.reduce_while({:ok, []}, fn entry, {:ok, acc} ->
      case act(entry, step, registry, run) do
        {:ok, act} -> {:cont, {:ok, acc ++ [act]}}
        {:error, reason} -> {:halt, {:error, ["step #{step["name"]} #{reason}"]}}
      end
    end)
  end

  defp act(%{"type" => "submit", "form" => form}, _step, _registry, _run),
    do:
      {:error,
       "submits form #{form}, and the deployment does not prove a form submit of an " <>
         "operated run yet"}

  defp act(
         %{"type" => "row_action", "id" => id, "on" => on, "surface" => surface},
         step,
         registry,
         run
       ) do
    with {:ok, action} <- row_action(registry, surface || step["surface"], id),
         {:ok, record} <- binding(run, on) do
      {:ok, %{resource: action.resource, action: action.ash_action, record_id: record.id, on: on}}
    end
  end

  defp row_action(registry, surface, id) do
    surface = if is_binary(surface), do: String.to_existing_atom(surface), else: surface

    case registry.surface(surface) do
      %{ui: ui} when ui != nil ->
        case Enum.find(AshA2ui.Manifest.for_surface(ui, []).row_actions, &(&1.id == id)) do
          nil -> {:error, "acts with row action #{id}, which surface #{surface} does not declare"}
          action -> {:ok, action}
        end

      _other ->
        {:error, "acts on surface #{surface}, which is not an A2UI surface"}
    end
  end

  defp binding(run, on) do
    case Map.fetch(run.bindings, on) do
      {:ok, %{id: _id} = record} -> {:ok, record}
      _other -> {:error, "acts on #{on}, which the run did not bind"}
    end
  end

  # --- The audit rows ---------------------------------------------------------------

  defp rows(step, acts, run) do
    case Map.get(run.personas, step["as"]) do
      persona when is_binary(persona) ->
        rows(step, acts, run, persona)

      _none ->
        {:error, ["step #{step["name"]}: its persona #{step["as"]} is bound to no account"]}
    end
  end

  defp rows(step, acts, run, persona) do
    name = step["name"]
    found = Enum.map(acts, &{&1, events(&1, run)})
    own = for {_act, events} <- found, event <- events, event.user_id == persona, do: event
    correlations = own |> Enum.map(& &1.correlation_id) |> Enum.uniq()

    case missing(name, found) ++ foreign(step, found, persona) ++ correlation(name, correlations) do
      [] ->
        sequences = Enum.map(own, & &1.sequence)

        {:ok,
         %{
           step: name,
           correlation_id: hd(correlations),
           from: Enum.min(sequences),
           to: Enum.max(sequences)
         }}

      reasons ->
        {:error, reasons}
    end
  end

  defp missing(name, found) do
    for {act, []} <- found do
      "step #{name} has no audit row of #{describe(act)} between the run's begin and finish"
    end
  end

  defp foreign(step, found, persona) do
    for {act, events} <- found,
        others <- [Enum.reject(events, &(&1.user_id == persona))],
        others != [] do
      writers = others |> Enum.map(&(&1.user_id || "a system actor")) |> Enum.uniq()

      "step #{step["name"]}: #{describe(act)} was also written by #{Enum.join(writers, ", ")} " <>
        "during the run, not only by its persona #{step["as"]}"
    end
  end

  defp correlation(_name, []), do: []
  defp correlation(_name, [id]) when is_binary(id), do: []

  defp correlation(name, [nil]),
    do: ["step #{name}: its audit rows carry no correlation id, so they are no one operation"]

  defp correlation(name, ids),
    do: [
      "step #{name}: its audit rows carry #{length(ids)} correlation ids " <>
        "(#{Enum.map_join(ids, ", ", &inspect/1)}); a step is one operation"
    ]

  # The record is one the run bound, in the run's tenant, so its rows are the tenant's
  # whatever chain they sit in: a resource that is not tenant-scoped (a person) writes its
  # rows to the chain of no organization.
  defp events(act, run) do
    %{resource: resource, action: action, record_id: record_id} = act

    EventLog
    |> Ash.Query.filter(
      resource == ^resource and action == ^action and record_id == ^record_id and
        occurred_at >= ^run.begun_at and occurred_at <= ^run.finished_at
    )
    |> Ash.Query.sort(sequence: :asc)
    |> Ash.read!(authorize?: false)
  end

  defp describe(act), do: "#{inspect(act.resource)}.#{act.action} on #{act.on} (#{act.record_id})"

  # Each step's rows come after the rows of the step before it.
  defp order(proven) do
    proven
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.flat_map(fn [earlier, later] ->
      if later.from > earlier.to,
        do: [],
        else: [
          "step #{later.step}'s audit rows (from sequence #{later.from}) were written before " <>
            "step #{earlier.step}'s (to sequence #{earlier.to}): the rows are out of the " <>
            "declared order"
        ]
    end)
  end

  # --- Tasks and records ------------------------------------------------------------

  defp tasks(ir, run) do
    expected =
      for step <- ir["steps"],
          %{"type" => "task"} = task <- step["body"],
          do: {step["name"], task}

    if expected != [], do: ProcessTasks.sweep!(run.tenant)

    Enum.reduce(expected, {%{}, []}, fn {step, task}, {found, reasons} ->
      case task_found(task, run) do
        {:ok, entry} -> {Map.update(found, step, [entry], &(&1 ++ [entry])), reasons}
        {:error, reason} -> {found, reasons ++ ["step #{step} #{reason}"]}
      end
    end)
  end

  defp task_found(
         %{"process" => process, "task" => task, "state" => state, "subject" => subject},
         run
       ) do
    with {:ok, record} <- binding(run, subject),
         {:ok, %{state: found, instance: instance}} <-
           ProcessTasks.state(process, task, record, since: run.begun_at) do
      if Atom.to_string(found) == state,
        do:
          {:ok,
           %{process: process, task: task, state: found, subject: subject, instance: instance}},
        else:
          {:error,
           "expects task #{task} of #{process} #{state} for #{subject}, and it is #{found}"}
    else
      {:error, reason} ->
        {:error, "expects task #{task} of #{process} #{state} for #{subject}: #{reason}"}
    end
  end

  defp records(ir, run) do
    for step <- ir["steps"],
        %{"type" => "expect", "record" => %{"binding" => binding, "attributes" => attributes}} <-
          step["body"],
        reason <- record_problems(binding, attributes, run) do
      "step #{step["name"]} #{reason}"
    end
  end

  defp record_problems(binding, attributes, run) do
    case binding(run, binding) do
      {:ok, record} ->
        record = Ash.reload!(record, authorize?: false)

        for {attribute, expected} <- attributes,
            found <- [Map.get(record, String.to_existing_atom(attribute))],
            to_string(found) != to_string(expected) do
          "expects #{binding}'s #{attribute} to be #{expected}, and it is #{found}"
        end

      {:error, reason} ->
        [reason]
    end
  end
end
