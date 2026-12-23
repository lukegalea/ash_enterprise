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
    * `:read_at` is when the shell read the attention badge, another of the same.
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
    * Where a process stands (`expect task:`) is read, never made, by
      `AshEnterprise.Journeys.ProcessTasks`, which a deployment proving an
      operated run reads too.
    * The scheduled work is the trigger sweep of the world's organization, the job
      the cron runs every minute in production (`AshBpmn.Triggers.CronSweep`). The
      browser tier runs no job runner, so the runner runs it before each `task/2`
      ask (`run_scheduled/1`). It starts what a recipe the world published asks
      for, from the events a step's action recorded, and nothing else.
  """

  @behaviour AshBrowserTests.Journeys.Host

  import ExUnit.Assertions
  import PhoenixTest
  import AshBrowserTests.Browser, only: [assert_connected: 1]

  require Ash.Query

  alias AshEnterprise.Accounts.Team
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Journeys.ProcessTasks
  alias AshEnterprise.Journeys.Surfaces
  alias AshEnterprise.Journeys.World
  alias AshEnterpriseWeb.E2E.Login

  @impl true
  def path(:mission, %{mission: mission}), do: "#{Surfaces.path(:missions)}/#{mission.id}"
  def path(surface, _bindings), do: Surfaces.path(surface)

  @impl true
  def sign_in(conn, user, _context), do: Login.as(conn, %{user: user})

  @impl true
  def manifest_opts(locale), do: AshEnterpriseWeb.Locale.a2ui_opts(locale)

  @impl true
  def mask(:as_of), do: ~s([id$="-as-of"])

  # The shell's "read at" time beside the attention badge, a request-time label too.
  def mask(:read_at), do: ~S{#context-attention dd > span.opacity-70:not([id])}

  # The time a person acted, written by their own action during the run, so no
  # seed can pin it.
  def mask(:acted_at), do: ~s(td[data-a2ui-column="signed_at"])

  # GAP: server-translated boolean labels in the admin catalog (lukegalea/ash_a2ui#160).
  # The catalog formats a boolean cell as "Yes" or "No" in every locale
  # (`formatDisplayValue/2`), so a French figure of a table with a boolean
  # column shows English. Masked until the catalog takes the labels from the
  # server's translations.
  def mask(:yes_no), do: ~s(td[data-a2ui-column="is_default"])

  # When a task opened, on the wall clock and as an age ("just now"): the engine
  # writes it, so no seed can pin it. A card's meta field carries no
  # column attribute, so it is found by the component id of its value.
  def mask(:waiting_since), do: ~s([data-a2ui-id$="_meta_value_waiting_since"])

  @impl true
  def visible_data(bindings) do
    [AshEnterprise.Brand.product_name(), World.organization_name(), "ctrl p"] ++
      Enum.flat_map(bindings, &record_data/1)
  end

  # A person of the old system is one of the rows the page lists, and the page lists
  # them all, in the legacy estate's organization.
  defp record_data({_binding, %AshEnterprise.Legacy.User{organization_id: tenant}}) do
    organization =
      Ash.get!(AshEnterprise.Accounts.Organization, tenant, authorize?: false).name

    rows =
      AshEnterprise.Legacy.User
      |> Ash.read!(authorize?: false, tenant: tenant)
      |> Enum.flat_map(fn row ->
        for value <- [row.full_name, row.login, row.email, row.legacy_state, row.legacy_id],
            value not in [nil, ""],
            do: to_string(value)
      end)

    [organization | rows]
  end

  # What a signer row shows as data: the policy's title and words, the
  # fingerprint and address of the document version, and when it was asked and
  # acted on. The sentences around them are the application's, and must be
  # translated.
  defp record_data({_binding, %AshEnterprise.Signatures.Signer{} = signer}) do
    signer = Ash.reload!(signer, authorize?: false)

    [entry] =
      AshEnterprise.Signatures.Documents.for_requests(
        [signer.request_id],
        signer.organization_id
      )[signer.request_id]

    times =
      [signer.notified_at, signer.viewed_at, signer.consented_at, signer.signed_at]
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&Calendar.strftime(&1, "%b %-d, %Y, %H:%M"))

    times ++
      [
        entry.title,
        entry.sha256,
        AshEnterprise.Signatures.Documents.path(entry.version_id)
      ] ++
      String.split(AshEnterprise.Journeys.World.Acknowledgement.text(), "\n", trim: true)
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

  # A match candidate is the pair its surface shows: the staged label, the
  # two names, the emails, which side survived, the score, the matcher's
  # explanation and the batch label. A name the surface projects that the
  # candidate does not load (`review_stage` is one) contributes nothing.
  defp record_data({_binding, %AshEnterprise.Mdm.MatchCandidate{} = candidate}) do
    fields = [
      :staged_label,
      :staged_name,
      :golden_name,
      :name_survivor,
      :staged_email,
      :golden_email,
      :email_survivor,
      :score,
      :explanation_text,
      :staged_batch_label
    ]

    candidate = Ash.reload!(candidate, authorize?: false)

    fields
    |> Enum.flat_map(&pair_value(candidate, &1))
  end

  # A morning brief and its approval task show what the records hold: the day, the
  # outline, the draft and its meetings, and the task's and process's step names.
  # The subject's label and outline are composed by the server in English in every
  # locale, so they are counted as the record's text.
  defp record_data({_binding, %AshEnterprise.Agents.MorningBrief{} = brief}) do
    brief =
      Ash.load!(brief, [:headline, :summary, :draft_text, events: [:title, :location]],
        authorize?: false
      )

    [brief.headline, brief.summary, brief.draft_text]
    |> Enum.concat(Enum.flat_map(brief.events, &[&1.title, &1.location]))
    |> Enum.reject(&is_nil/1)
    |> Enum.flat_map(&String.split(&1, "\n", trim: true))
  end

  defp record_data({_binding, %AshEnterprise.Bpmn.HumanTask{} = task}) do
    task =
      Ash.load!(task, [:subject_label, :subject_outline, :name, :subject_detail],
        authorize?: false
      )

    [task.name, task.subject_label, task.subject_outline, task.subject_detail]
    |> Enum.reject(&is_nil/1)
    |> Enum.flat_map(&String.split(&1, "\n", trim: true))
  end

  # A finding is a row of the ledger, and the ledger shows every control's row for
  # the tenant: their ids, subject and the engine's explanation are data.
  defp record_data({_binding, %AshCompliance.Resources.Finding{organization_id: tenant}}) do
    AshCompliance.Resources.Finding
    |> Ash.read!(authorize?: false, tenant: tenant)
    |> Enum.filter(&(&1.organization_id == tenant))
    |> Enum.flat_map(&[&1.control_id, &1.subject_id, &1.explanation])
    |> Enum.reject(&is_nil/1)
  end

  # A mission shows when a person approved it and when its newest run started, as the
  # surface formats them.
  defp record_data({_binding, %AshEnterprise.Execution.Mission{} = mission}) do
    mission = Ash.reload!(mission, authorize?: false)

    runs =
      AshEnterprise.Execution.list_agent_runs!(
        authorize?: false,
        tenant: mission.organization_id,
        query: [filter: [mission_id: mission.id]]
      )

    for at <- [mission.approved_at | Enum.map(runs, & &1.created_on)],
        at != nil,
        do: Calendar.strftime(at, "%b %-d, %Y, %H:%M")
  end

  # A judgment waiting for a verdict is its wording, subject, the judged text, the
  # ids it is filed under, and the instant it started waiting.
  # GAP: the lean sentence is written in English by ash_judgments
  # (`AshJudgments.Banding.Review.describe_lean/2`), so a French reader sees it in
  # English (lukegalea/ash_judgments#78).
  defp record_data({_binding, %AshEnterprise.SystemOne.Banding{} = banding}) do
    fields = [:question_text, :subject, :judged_excerpt, :judged_text, :lean, :question, :family]

    loaded =
      Ash.load!(banding, fields,
        actor: AshEnterprise.Platform.SystemActor.process(),
        tenant: banding.organization_id
      )

    waiting = Ash.reload!(banding, authorize?: false, tenant: banding.organization_id).banded_at

    [Calendar.strftime(waiting, "%b %-d, %Y, %H:%M")] ++
      for field <- fields, value = Map.get(loaded, field), do: to_string(value)
  end

  # A decision is its key, its name, the inputs it declares with their types, and
  # its rules' ids: what a person typed into the document, not the page's words.
  defp record_data({_binding, %AshEnterprise.Decisions.Definition{} = definition}) do
    inputs =
      definition
      |> AshDecisions.Trial.inputs()
      |> Enum.flat_map(&[&1.name, to_string(&1.type)])

    rules = ~w(rule_privileged rule_elevated_thin rule_elevated_argued
               rule_standard_thin rule_standard_argued)

    # The keys of the other baselines the catalogue lists beside it.
    keys = [definition.key, "canonical_planning.requirements", "mdm_match.bands"]

    keys ++ [definition.name, "RiskTier", "UNIQUE", "high", "elevated"] ++ inputs ++ rules
  end

  defp record_data(_other), do: []

  defp pair_value(candidate, field) do
    case Ash.load(candidate, [field], authorize?: false) do
      {:ok, loaded} -> loaded_value(loaded, field)
      _not_loadable -> []
    end
  end

  defp loaded_value(loaded, field) do
    case Map.get(loaded, field) do
      nil -> []
      value -> [to_string(value)]
    end
  end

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
  def task(%{process: process, task: task, subject: subject}, _context),
    do: ProcessTasks.state(process, task, subject)

  @impl true
  def run_scheduled(%{bindings: bindings}) do
    tenants =
      for {_binding, record} <- bindings,
          {:ok, tenant} <- [ProcessTasks.tenant_of(record)],
          uniq: true,
          do: tenant

    case tenants do
      [] -> {:error, "no bound record names an organization to sweep"}
      tenants -> Enum.each(tenants, &ProcessTasks.sweep!/1)
    end
  end

  # --- Operated runs --------------------------------------------------------------
  #
  # Against a deployment, the run is begun and finished over its API, as the operated
  # tenant's administrator persona (`AshEnterpriseWeb.OperatedRunController`), and each
  # persona signs in through the real sign-in form with the password the credentials
  # file holds. Nothing here reads the deployment's database.

  @impl true
  def operated_begin(begun, credentials, context) do
    body = Map.take(begun, [:journey, :locale, :version, :declaration_hash])

    case operated_api(context, "/api/journeys/operated/runs", credentials, body, 201) do
      {:ok, %{"id" => id, "bindings" => bindings}} ->
        {:ok,
         %{
           token: id,
           bindings:
             Map.new(bindings, fn {binding, record_id} ->
               {String.to_existing_atom(binding), %{id: record_id}}
             end)
         }}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @impl true
  def operated_sign_in(conn, %{name: name}, credentials, context) do
    %{"email" => email, "password" => password} =
      credentials["personas"][Atom.to_string(name)]

    conn
    |> visit("/sign-in")
    |> assert_connected()
    |> fill_in(auth_label(context.locale, "Email"), with: email)
    |> fill_in(auth_label(context.locale, "Password"), with: password)
    |> click_button(auth_label(context.locale, "Sign in"))
    |> refute_path("/sign-in", timeout: 15_000)
    |> landed()
  end

  # The persona is handed to the walk once the page it landed on has settled. The
  # launcher reads what it shows off its LiveView after it connects, and is busy
  # until those reads answer. Here every persona's requests share the test's one
  # sandbox owner, and a page left mid-read takes a read with it: killed while it
  # held the owner's connection, it takes that connection down for the rest of the
  # run (issue #242).
  defp landed(conn) do
    {conn, _state} = AshBrowserTests.Settle.wait!(conn)
    conn
  end

  @impl true
  def operated_finish(token, manifest, credentials, context) do
    body = %{manifest: AshJourneys.Manifest.to_json(manifest)}

    case operated_api(
           context,
           "/api/journeys/operated/runs/#{token}/finish",
           credentials,
           body,
           200
         ) do
      {:ok, %{"outcome" => outcome}} when outcome in ["passed", "failed", "errored"] ->
        {:ok, "the deployment recorded run #{token}: #{outcome}"}

      {:ok, %{"outcome" => outcome, "reasons" => reasons}} ->
        {:error, "the deployment #{outcome} run #{token}: #{Enum.join(reasons, "; ")}"}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # The sign-in form's labels, in the run's language: the `auth` Gettext domain.
  defp auth_label(locale, msgid) do
    Gettext.with_locale(AshEnterpriseWeb.Gettext, locale, fn ->
      Gettext.dgettext(AshEnterpriseWeb.Gettext, "auth", msgid)
    end)
  end

  defp operated_api(context, path, credentials, body, ok_status) do
    case Req.post(context.base_url <> path,
           json: body,
           auth: {:bearer, credentials["key"]},
           retry: false,
           # A finish waits for the deployment's processes to reach the tasks the journey
           # expects, up to its settle time (30 seconds by default), before it answers.
           receive_timeout: 120_000
         ) do
      {:ok, %Req.Response{status: ^ok_status, body: body}} ->
        {:ok, body}

      {:ok, %Req.Response{status: status, body: %{"message" => message}}} ->
        {:error, "#{path} answered #{status}: #{message}"}

      {:ok, %Req.Response{status: status}} ->
        {:error, "#{path} answered #{status}"}

      {:error, exception} ->
        {:error, Exception.message(exception)}
    end
  end
end
