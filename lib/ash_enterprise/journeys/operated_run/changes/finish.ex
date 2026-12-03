defmodule AshEnterprise.Journeys.OperatedRun.Changes.Finish do
  @moduledoc """
  Finishes an operated run (`AshEnterprise.Journeys.OperatedRun`) with the runner's manifest:
  proves it from what this deployment recorded (`AshEnterprise.Journeys.OperatedProof`),
  dates it by this deployment's clock and records it (`AshEnterprise.Journeys.EvidenceSink`).

  A second finish, or a finish by anyone but the run's administrator persona, is an error and
  writes nothing. Everything else closes the run with an outcome (see the resource's
  moduledoc).
  """

  use Ash.Resource.Change

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Journeys.{EvidenceSink, OperatedProof, OperatedRun, OperatedTenant}
  alias AshJourneys.Manifest

  @impl true
  def change(changeset, _opts, context) do
    Ash.Changeset.before_action(changeset, &finish(&1, context.actor))
  end

  defp finish(changeset, actor) do
    run = changeset.data

    cond do
      run.finished_at != nil ->
        Ash.Changeset.add_error(changeset,
          message: "run #{run.id} was already finished (#{run.outcome}); a run is finished once"
        )

      actor == nil or Map.get(actor, :id) != administrator(run) ->
        Ash.Changeset.add_error(changeset,
          message: "a run is finished by the administrator persona that began it"
        )

      true ->
        now = DateTime.utc_now()
        manifest = Ash.Changeset.get_argument(changeset, :manifest)

        case outcome(run, manifest, now) do
          {:error, error} ->
            Ash.Changeset.add_error(changeset, message: error)

          {outcome, reasons, details} ->
            Ash.Changeset.force_change_attributes(
              changeset,
              Map.merge(%{finished_at: now, outcome: outcome, reasons: reasons}, details)
            )
        end
    end
  end

  # The administrator persona is the one the journey's world binds as tenant_admin.
  defp administrator(run) do
    case Map.fetch(OperatedTenant.journeys(), run.journey) do
      {:ok, %{ir: ir}} -> Map.get(run.bindings, OperatedTenant.admin_binding(ir))
      :error -> nil
    end
  end

  defp outcome(run, json, now) do
    with :ok <- in_window(run, now),
         {:ok, journey} <- journey(run),
         {:ok, manifest} <- read(json),
         :ok <- of_this_run(manifest, run),
         {:ok, manifest, details} <- proven(manifest, journey, run, now) do
      record(manifest, journey, run, now, details)
    else
      {:refused, reasons} -> {:refused, reasons, %{}}
      {:errored, reasons, details} -> {:errored, reasons, details}
    end
  end

  defp in_window(run, now) do
    limit = OperatedRun.window_minutes() * 60

    if DateTime.diff(now, run.begun_at, :second) <= limit,
      do: :ok,
      else:
        {:refused,
         [
           "the run was finished #{DateTime.diff(now, run.begun_at, :second)}s after it began, " <>
             "outside its #{OperatedRun.window_minutes()}-minute window"
         ]}
  end

  defp journey(run) do
    case Map.fetch(OperatedTenant.journeys(), run.journey) do
      {:ok, journey} ->
        {:ok, journey}

      :error ->
        {:refused, ["journey #{run.journey} is no longer one this deployment runs operated"]}
    end
  end

  defp read(json) do
    case Manifest.from_json(json) do
      {:ok, manifest} ->
        {:ok, manifest}

      {:error, problems} ->
        {:refused, Enum.map(problems, &("the manifest does not read: " <> &1))}
    end
  end

  defp of_this_run(manifest, run) do
    case Enum.filter(identity(manifest, run) ++ commits(manifest, run), &is_binary/1) do
      [] -> :ok
      reasons -> {:refused, reasons}
    end
  end

  defp identity(manifest, run) do
    [
      manifest.environment != :operated &&
        "the manifest is of a #{manifest.environment} run, not an operated one",
      manifest.journey != run.journey &&
        "the manifest is of journey #{manifest.journey}, not #{run.journey}",
      manifest.locale != run.locale &&
        "the manifest is in locale #{manifest.locale}, not #{run.locale}",
      manifest.version != run.version &&
        "the manifest is of version #{manifest.version}, not #{run.version}",
      manifest.declaration_hash != run.declaration_hash &&
        "the manifest proves declaration #{short(manifest.declaration_hash)}, not " <>
          short(run.declaration_hash)
    ]
  end

  defp commits(manifest, run) do
    deployed = Application.get_env(:ash_enterprise, :deployment_commit)

    [
      manifest.commit != run.commit &&
        "the manifest is of commit #{short(manifest.commit)}, but the run began on " <>
          short(run.commit),
      run.commit != deployed &&
        "the run began on commit #{short(run.commit)}, but this deployment now runs " <>
          short(deployed)
    ]
  end

  # An errored run reached no verdict: nothing is proven or recorded. A failed one is
  # recorded as it failed. A passed one is proven, and then carries what this deployment
  # found: its clock, each acting step's correlation id and each expected task.
  defp proven(%Manifest{status: :errored} = manifest, _journey, _run, _now) do
    errors = for step <- manifest.steps, step.error, do: "step #{step.name}: #{step.error}"
    {:errored, ["the run errored, so it reached no verdict" | errors], %{run_id: manifest.run_id}}
  end

  defp proven(%Manifest{status: :failed} = manifest, _journey, run, now),
    do: {:ok, %{manifest | started_at: run.begun_at, finished_at: now}, %{}}

  defp proven(%Manifest{status: :passed} = manifest, journey, run, now) do
    proving = %{
      tenant: run.organization_id,
      begun_at: run.begun_at,
      finished_at: now,
      bindings: bindings(run),
      personas: run.personas
    }

    case OperatedProof.prove(journey, proving) do
      {:ok, %{proof: proof, tasks: tasks}} ->
        correlations = Map.new(proof)

        steps =
          Enum.map(manifest.steps, fn step ->
            %{
              step
              | correlation_id: Map.get(correlations, step.name, step.correlation_id),
                tasks: Map.get(tasks, step.name, step.tasks)
            }
          end)

        {:ok, %{manifest | steps: steps, started_at: run.begun_at, finished_at: now},
         %{proof: correlations}}

      {:error, reasons} ->
        {:refused, ["this deployment cannot prove the run: " | reasons]}
    end
  end

  defp record(manifest, journey, run, now, details) do
    # The proof keeps the declared order of the steps it proves.
    proof =
      for step <- manifest.steps,
          id <- [Map.get(details[:proof] || %{}, step.name)],
          id != nil,
          do: {step.name, id}

    opts =
      [organization_id: run.organization_id, now: now] ++
        if(manifest.status == :passed, do: [proof: proof], else: [])

    case EvidenceSink.record(manifest, journey.ir, opts) do
      :ok ->
        {manifest.status, [], Map.merge(details, %{run_id: manifest.run_id})}

      {:error, {:not_evidence, reasons}} ->
        {:refused, reasons, Map.merge(details, %{run_id: manifest.run_id})}

      {:error, error} ->
        {:error, "the run could not be recorded: #{inspect(error)}"}
    end
  end

  defp bindings(run) do
    Map.new(run.bindings, fn {binding, id} ->
      {binding, Ash.get!(User, id, authorize?: false)}
    end)
  end

  defp short(nil), do: "(none)"
  defp short(value), do: String.slice(to_string(value), 0, 12)
end
