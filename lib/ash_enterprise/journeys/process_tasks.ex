defmodule AshEnterprise.Journeys.ProcessTasks do
  @moduledoc """
  Where a process task stands, for a journey's `expect task:`: read, never made.

  The browser tier asks it of the seeded world (`AshEnterpriseWeb.E2E.JourneyHost`), and a
  deployment asks it of an operated run (`AshEnterprise.Journeys.OperatedProof`).

  The process the journey names must be one the process registry knows
  (`AshEnterprise.Journeys.Processes`), and its instance is the one about the subject
  record, in that record's organization, under a definition with that key. An instance is
  about a record when the record is its subject, or when its subject is an occurrence whose
  subject is the record: a recipe starts its process with the occurrence that matched as
  the subject. With `since:`, only an instance started at or after that instant counts, so
  an earlier run's instance about the same record is not this run's.

  The task waits while it is open or claimed, and is completed once done. No instance, two
  instances, a task not reached or cancelled, or an instance that failed before it, is an
  error naming what was found.
  """

  require Ash.Query

  alias AshEnterprise.Accounts.BusinessUnit
  alias AshEnterprise.Automation.Occurrence
  alias AshEnterprise.Bpmn.{Definition, HumanTask, Instance}
  alias AshEnterprise.Journeys.Processes

  @doc """
  The state of task `task` of process `process` about `subject` (a record with an `id` and an
  `owning_business_unit_id`): `{:ok, %{state: :waiting | :completed, instance: id}}`, or
  `{:error, reason}`. Option `:since`, a `DateTime`: count only instances started then or later.
  """
  @spec state(String.t(), String.t(), map(), keyword()) ::
          {:ok, %{state: :waiting | :completed, instance: String.t()}} | {:error, String.t()}
  def state(process, task, subject, opts \\ []) do
    with {:ok, _xml} <- registered(process),
         {:ok, tenant} <- tenant_of(subject),
         {:ok, instance} <- instance(process, subject, tenant, opts[:since]) do
      task_state(instance, task, tenant)
    end
  end

  @doc """
  Runs the trigger sweep of organization `tenant` now: the job the cron runs every minute
  (`AshBpmn.Triggers.CronSweep`), as Oban would run it. It starts what a recipe the tenant
  published asks for, from the events recorded since the last sweep, and nothing else.
  Answers `:ok` or raises.
  """
  @spec sweep!(String.t()) :: :ok
  def sweep!(tenant) do
    :ok = AshBpmn.Triggers.SweepWorker.perform(%Oban.Job{args: %{"tenant" => tenant}})
  end

  @doc "The organization `record` belongs to, through its owning business unit."
  @spec tenant_of(map()) :: {:ok, String.t()} | {:error, String.t()}
  def tenant_of(%{owning_business_unit_id: unit_id}) when is_binary(unit_id) do
    case Ash.get(BusinessUnit, unit_id, authorize?: false) do
      {:ok, %{organization_id: tenant}} -> {:ok, tenant}
      _other -> {:error, "the subject's business unit #{unit_id} does not read"}
    end
  end

  def tenant_of(subject),
    do: {:error, "#{inspect(subject, limit: 3)} has no business unit to find its organization by"}

  defp registered(process) do
    case Processes.process(process) do
      nil -> {:error, "the process registry knows no process #{process}"}
      xml -> {:ok, xml}
    end
  end

  defp instance(process, %{id: subject_id}, tenant, since) do
    definitions =
      Definition
      |> Ash.Query.filter(key == ^process)
      |> Ash.read!(authorize?: false, tenant: tenant)
      |> Enum.map(& &1.id)

    # A process a recipe started from an occurrence has that occurrence as its subject,
    # and the occurrence names the record it is about.
    occurrences =
      Occurrence
      |> Ash.Query.filter(subject == ^to_string(subject_id))
      |> Ash.read!(authorize?: false, tenant: tenant)
      |> Enum.map(& &1.id)

    Instance
    |> Ash.Query.filter(
      subject_id in ^[subject_id | occurrences] and definition_id in ^definitions
    )
    |> started_since(since)
    |> Ash.read!(authorize?: false, tenant: tenant)
    |> case do
      [instance] ->
        {:ok, instance}

      [] ->
        {:error, "no #{process} instance is about #{subject_id}#{since_text(since)}"}

      instances ->
        {:error,
         "#{length(instances)} #{process} instances are about #{subject_id}#{since_text(since)}, not one"}
    end
  end

  defp started_since(query, nil), do: query
  defp started_since(query, since), do: Ash.Query.filter(query, inserted_at >= ^since)

  defp since_text(nil), do: ""
  defp since_text(since), do: " since #{DateTime.to_iso8601(since)}"

  defp task_state(instance, task, tenant) do
    instance_id = instance.id

    statuses =
      HumanTask
      |> Ash.Query.filter(instance_id == ^instance_id and node_id == ^task)
      |> Ash.read!(authorize?: false, tenant: tenant)
      |> Enum.map(& &1.status)

    cond do
      Enum.any?(statuses, &(&1 in [:open, :claimed])) ->
        {:ok, %{state: :waiting, instance: instance_id}}

      statuses != [] and Enum.all?(statuses, &(&1 == :completed)) ->
        {:ok, %{state: :completed, instance: instance_id}}

      statuses != [] ->
        {:error, "task #{task} of instance #{instance_id} is #{inspect(statuses)}"}

      true ->
        {:error, "instance #{instance_id} is #{instance.status} and has not reached task #{task}"}
    end
  end
end
