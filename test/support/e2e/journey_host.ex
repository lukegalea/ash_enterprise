defmodule AshEnterpriseWeb.E2E.JourneyHost do
  @moduledoc """
  What the browser tier needs to walk this application's journeys
  (`AshBrowserTests.Journeys.Host`), beside what the journey modules already name
  (`AshEnterprise.Journeys.Surfaces`, `Personas` and `World`).

    * A persona signs in through the session cookie (`AshEnterpriseWeb.E2E.Login`),
      in a browser context whose locale is the journey's; the app answers in that
      context's language (`AshEnterpriseWeb.Locale`, from `Accept-Language`).
    * Surfaces render in the locale the run is in, so row actions are found by
      the labels the reader sees.
    * `:as_of` is the page header's "As of" time, the one request-time label on a
      surface page. It cannot be pinned by a seed, so a figure masks it.
    * `:yes_no` is the teams table's default column, which the catalog writes in
      English in every locale (see `mask/1`).
    * What the pseudo-locale run does not count as untranslated: the product's
      name, the seeded organization's, the command palette's key hint, and each
      seeded person's email and creation time, and the names and descriptions of
      the teams in the administrator's organization.
    * The audit proof: the `audit_events` row the step's row action or form
      submit wrote, by its action on its resource, about the record it acted on,
      with the step's correlation id and no earlier than the step began. A
      LiveView keeps one correlation id for its whole life
      (`AshEnterprise.Platform.TelemetryCorrelation`), so the correlation id alone
      would also find an earlier step's rows.
    * The record a create form wrote is found by its audit row too: the one
      `audit_events` row of that action on that resource since the step began.
      The browser test's sandbox sees no other test's rows.
    * Where a process stands (`expect task:`) is read, never made: the process
      the journey names must be one the process registry knows
      (`AshEnterprise.Journeys.Processes`), and its instance is the one about the
      bound record, in that record's organization, under a definition with that
      key. An instance is about a record when the record is its subject, or when
      its subject is an occurrence whose subject is the record: a recipe starts
      its process with the occurrence that matched as the subject. The task
      waits while it is open or claimed, and is completed once done. No
      instance, two instances, a task not reached or cancelled, or an instance
      that failed before it, is an error naming what was found.
    * The scheduled work is the trigger sweep of the world's organization, the job
      the cron runs every minute in production (`AshBpmn.Triggers.CronSweep`). The
      browser tier runs no job runner, so the runner runs it before each `task/2`
      ask (`run_scheduled/1`). It starts what a recipe the world published asks
      for, from the events a step's action recorded, and nothing else.
  """

  @behaviour AshBrowserTests.Journeys.Host

  import ExUnit.Assertions

  require Ash.Query

  alias AshEnterprise.Accounts.{BusinessUnit, Team}
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Automation.Occurrence
  alias AshEnterprise.Bpmn.{Definition, HumanTask, Instance}
  alias AshEnterprise.Journeys.Processes
  alias AshEnterprise.Journeys.Surfaces
  alias AshEnterprise.Journeys.World
  alias AshEnterpriseWeb.E2E.Login

  @impl true
  def path(surface, _bindings), do: Surfaces.path(surface)

  @impl true
  def sign_in(conn, user, _context), do: Login.as(conn, %{user: user})

  @impl true
  def manifest_opts(locale), do: AshEnterpriseWeb.Locale.a2ui_opts(locale)

  @impl true
  def mask(:as_of), do: ~s([id$="-as-of"])

  # GAP: server-translated boolean labels in the admin catalog (lukegalea/ash_a2ui#160).
  # The catalog formats a boolean cell as "Yes" or "No" in every locale
  # (`formatDisplayValue/2`), so a French figure of a table with a boolean
  # column shows English. Masked until the catalog takes the labels from the
  # server's translations.
  def mask(:yes_no), do: ~s(td[data-a2ui-column="is_default"])

  @impl true
  def visible_data(bindings) do
    [AshEnterprise.Brand.product_name(), World.organization_name(), "ctrl p"] ++
      Enum.flat_map(bindings, &record_data/1)
  end

  # A person is their email, and the instant their row was created, as the
  # surface formats it: the pseudo-locale has no date formats of its own. The
  # administrator's organization also shows its teams' names, as named now.
  defp record_data({_binding, %{email: email} = user}) do
    %{created_on: created_on} = Ash.reload!(user, authorize?: false)
    created = Calendar.strftime(created_on, "%b %-d, %Y, %H:%M")
    [to_string(email), created | team_names(user)]
  end

  defp record_data({_binding, %Team{} = team}) do
    team = Ash.reload!(team, authorize?: false)
    Enum.reject([team.name, team.description], &is_nil/1)
  end

  defp record_data(_other), do: []

  defp team_names(%{__metadata__: %{journey_role: :tenant_admin}} = admin) do
    Team
    |> Ash.read!(authorize?: false, tenant: admin.organization_id)
    |> Enum.map(& &1.name)
  end

  defp team_names(_member), do: []

  @impl true
  def assert_audit(correlation_id, %{record: %{id: record_id}} = acted, _context) do
    events =
      EventLog
      |> Ash.Query.filter(correlation_id == ^correlation_id)
      |> Ash.read!(authorize?: false)

    proving = Enum.filter(events, &proves?(&1, acted))

    assert proving != [],
           "no audit row for #{inspect(acted.resource)}.#{acted.action} on #{record_id} " <>
             "with correlation id #{correlation_id} since #{DateTime.to_iso8601(acted.since)}; " <>
             "rows with that correlation id: " <>
             inspect(Enum.map(events, &{&1.resource, &1.action, &1.record_id, &1.occurred_at}))

    # The rows that prove it, which a run that captures evidence records.
    {:ok, Enum.map(proving, &to_string(&1.id))}
  end

  defp proves?(event, %{resource: resource, action: action, record: %{id: id}, since: since}) do
    event.resource == resource and event.action == action and event.record_id == id and
      DateTime.compare(event.occurred_at, since) != :lt
  end

  @impl true
  def created(%{resource: resource, action: action, since: since}, _context) do
    events =
      EventLog
      |> Ash.Query.filter(resource == ^resource and action == ^action and occurred_at >= ^since)
      |> Ash.read!(authorize?: false)

    case events do
      [event] ->
        Ash.get!(resource, event.record_id, authorize?: false, tenant: event.organization_id)

      events ->
        flunk(
          "expected one audit row of #{inspect(resource)}.#{action} since " <>
            "#{DateTime.to_iso8601(since)} to name the record it created, found #{length(events)}"
        )
    end
  end

  @impl true
  def task(%{process: process, task: task, subject: subject}, _context) do
    with {:ok, _xml} <- registered(process),
         {:ok, tenant} <- tenant_of(subject),
         {:ok, instance} <- instance(process, subject, tenant) do
      task_state(instance, task, tenant)
    end
  end

  @impl true
  def run_scheduled(%{bindings: bindings}) do
    tenants =
      for {_binding, record} <- bindings,
          {:ok, tenant} <- [tenant_of(record)],
          uniq: true,
          do: tenant

    case tenants do
      [] -> {:error, "no bound record names an organization to sweep"}
      tenants -> Enum.each(tenants, &sweep!/1)
    end
  end

  # The sweep the trigger cron runs for a tenant, as Oban would run it. It answers
  # :ok or raises, and a raise fails the step.
  defp sweep!(tenant) do
    :ok = AshBpmn.Triggers.SweepWorker.perform(%Oban.Job{args: %{"tenant" => tenant}})
  end

  defp registered(process) do
    case Processes.process(process) do
      nil -> {:error, "the process registry knows no process #{process}"}
      xml -> {:ok, xml}
    end
  end

  defp tenant_of(%{owning_business_unit_id: unit_id}) when is_binary(unit_id) do
    case Ash.get(BusinessUnit, unit_id, authorize?: false) do
      {:ok, %{organization_id: tenant}} -> {:ok, tenant}
      _other -> {:error, "the subject's business unit #{unit_id} does not read"}
    end
  end

  defp tenant_of(subject),
    do: {:error, "#{inspect(subject, limit: 3)} has no business unit to find its organization by"}

  defp instance(process, %{id: subject_id}, tenant) do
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
    |> Ash.read!(authorize?: false, tenant: tenant)
    |> case do
      [instance] ->
        {:ok, instance}

      [] ->
        {:error, "no #{process} instance is about #{subject_id}"}

      instances ->
        {:error, "#{length(instances)} #{process} instances are about #{subject_id}, not one"}
    end
  end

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
