defmodule AshBrowserTests.Journeys.Host do
  @moduledoc """
  What a host provides to run its journeys in a browser
  (`AshBrowserTests.Journeys`).

  A journey module already names the host's surface registry, personas and
  world (`AshJourneys.Journeys`); this is the part only a browser needs. Every
  `context` below is the test's ExUnit context, plus `:locale` (the journey's
  locale, a string), `:persona` (the persona's name) and `:bindings` (the
  world's bound records by binding name).
  """

  @doc "The path that opens surface `surface`, for `open` and `expect lands_on:`."
  @callback path(surface :: atom(), bindings :: %{atom() => term()}) :: String.t()

  @doc """
  Signs the browser session `conn` in as `actor`, the one
  `c:AshJourneys.Persona.actor/3` returned for the persona, and returns it. The
  persona's browser context already has the journey's locale
  (`AshBrowserTests.Journeys.framing/1`).
  """
  @callback sign_in(conn :: struct(), actor :: term(), context :: map()) :: struct()

  @doc """
  The options a surface renders with in `locale` (`:catalog`, `:locale`,
  `:gettext_backend`, …), for `AshA2ui.Manifest.for_surface/2` and the
  start-of-run check (`AshJourneys.Preflight.check/3`), so row actions are
  found by the labels the reader sees.
  """
  @callback manifest_opts(locale :: String.t()) :: keyword()

  @doc """
  The CSS selector of a masked region a journey's figure names
  (`mask: [{:as_of, width: "6rem"}]`). A plain CSS selector, not a Playwright
  one: it also styles the region to its fixed width for the capture.
  """
  @callback mask(region :: atom()) :: String.t()

  @doc """
  Asserts, for `expect audit: true`, the audit row one of the step's row actions
  or form submits wrote: by `acted.action` of `acted.resource`, about
  `acted.record` (the bound record the row action was performed on, or the
  record the form wrote), under the step's correlation id `correlation_id`, and
  written no earlier than `acted.since`, when the step began. Called once per
  row action and form submit of the step. Raises `ExUnit.AssertionError` when
  there is no such row.

  A correlation id can outlive a step (a LiveView may keep one for its whole
  life), so a row is the proof only when its action, its record and its time
  are the step's.
  """
  @callback assert_audit(
              correlation_id :: String.t(),
              acted :: %{
                resource: module(),
                action: atom(),
                record: struct(),
                since: DateTime.t()
              },
              context :: map()
            ) :: any()

  @doc """
  The record a create form's submit wrote, for `submit … as:` and for `expect
  audit: true` on that submit: by `acted.action` of `acted.resource`, written no
  earlier than `acted.since`, when the step began. A page shows no record's id,
  so only the host can find it (by its audit row, say). Raises
  `ExUnit.AssertionError` when there is not exactly one such record.

  An edit form's record needs no lookup: it is the row the step opened.
  """
  @callback created(
              acted :: %{resource: module(), action: atom(), since: DateTime.t()},
              context :: map()
            ) :: struct()

  @doc """
  The strings a figured region shows that are data, not interface copy: what the
  world's records say (`bindings`, by binding name) and the product's own name.
  The pseudo-locale run (`AshBrowserTests.Journeys`) does not count them as
  untranslated. Without it, every visible word of ASCII letters is.
  """
  @callback visible_data(bindings :: %{atom() => term()}) :: [String.t()]

  @doc """
  Where the process instance whose subject is `asked.subject` stands with user
  task `asked.task` of the process the host knows as `asked.process`, for
  `expect task:`: `{:ok, %{state: :waiting, instance: id}}` while the task waits
  for someone, `{:ok, %{state: :completed, instance: id}}` once it is done, and
  `{:error, reason}` while there is no such instance or it has not reached the
  task. `id` is the instance's id, which the run records.

  A journey that expects no task never calls it. The runner asks again until the
  answer is the expected state or a short timeout passes
  (`AshBrowserTests.Journeys.task!/6`), so a host whose engine moves the instance
  after the step's action returned is answered once it has. It only reads: a
  host never starts an instance or opens a task here.
  """
  @callback task(
              asked :: %{process: String.t(), task: String.t(), subject: struct()},
              context :: map()
            ) ::
              {:ok, %{state: :waiting | :completed, instance: term()}}
              | {:error, String.t()}

  @doc """
  Runs, once and in the test's process, the work the host's job scheduler would
  run on its own between a step's action and what it leads to: a cron-driven
  trigger sweep that starts a process from an event the step's action recorded,
  say. Before each `task/2` ask, the runner calls it
  (`AshBrowserTests.Journeys.task!/6`), so a host whose engine only moves when a
  scheduled job runs needs no job runner in the browser tier.

  It runs what production schedules, as production runs it, and nothing else: it
  never starts an instance or opens a task by itself. It may run several times
  for one expectation, so the work must be safe to repeat. Returns `:ok`; any
  other answer fails the step. Without it the runner only asks.
  """
  @callback run_scheduled(context :: map()) :: :ok

  @optional_callbacks mask: 1,
                      assert_audit: 3,
                      created: 2,
                      visible_data: 1,
                      task: 2,
                      run_scheduled: 1
end
