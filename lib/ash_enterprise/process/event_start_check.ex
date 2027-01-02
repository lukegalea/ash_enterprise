defmodule AshEnterprise.Process.EventStartCheck do
  @moduledoc """
  At every boot, says which organizations' events start the platform's process although the
  organization published one of its own and nobody chose between them.

  That is what a deploy leaves behind when it skipped the step that holds every organization at
  the version its events start (`AshEnterprise.Process.EventStarts`): the dispatch records a
  start like any other, so nothing else would say it. This runs the same comparison as that
  step's check and logs one error with the organization ids, the keys and the runbook.

  A warning of its own names the keys whose Binding holds another version than the
  organization's newest while nobody is recorded as having chosen it: no person, and no active
  release. Setup code writes such a Binding, and so does the step. Mostly it means that a later
  version was published and waits to be chosen, which is no fault; the message says so.

  ## What it says nothing about

    * A key whose Binding a person or an active release chose.
    * A key whose Binding holds the version that is the organization's newest.
    * A key the organization published nothing under and has no Binding for. Its events start the
      platform's process, which is what following a baseline is, also where they started nothing
      before the upgrade.
    * A decision route whose processes cannot be read from its table: no key could be named.

  `AshEnterprise.Release.bind_event_starts/1` without `apply` lists every row.

  It cannot tell a skipped step from an organization that follows the platform's process and has
  since published a version it does not use yet. The message says so, and the runbook how each is
  settled.

  ## It never holds up a start

  A task of its own beside the application's other boot checks. It reads and writes nothing, and a
  comparison that fails, on a database that is not migrated yet or cannot be reached, is a warning.

  Off in `:test` (`config :ash_enterprise, event_start_check?: false`), where there is no
  sandbox at boot; its tests call `run/1`.
  """

  require Logger

  alias AshEnterprise.Process.EventStarts

  @runbook "docs/runbooks/event-start-versions.md"

  @doc "A one-off boot task: compares every organization, then exits."
  @spec child_spec(term()) :: Supervisor.child_spec()
  def child_spec(_arg),
    do: %{id: __MODULE__, start: {Task, :start_link, [&run/0]}, restart: :temporary}

  @doc "Compares, and logs the rows nobody chose. `report` answers the rows to look at."
  @spec run((-> [EventStarts.row()])) :: {:ok, [EventStarts.row()]} | :error
  def run(report \\ &EventStarts.report/0) do
    rows = report.()
    replaced = EventStarts.replaced(rows)
    held = EventStarts.held_by_nobody(rows)

    if replaced != [], do: Logger.error(replaced_message(replaced))
    if held != [], do: Logger.warning(held_message(held))
    {:ok, replaced ++ held}
  rescue
    # The struct's name only: a database error can carry the values of a query.
    error -> failed(inspect(error.__struct__))
  catch
    kind, _reason -> failed(to_string(kind))
  end

  # The runbook comes first in each message: a log line may be cut off after a long list.
  defp failed(what) do
    Logger.warning(
      "See #{@runbook}: could not compare the process versions events start (#{what})."
    )

    :error
  end

  defp replaced_message(rows) do
    "See #{@runbook}: events start the platform's process where the organization published its " <>
      "own and nobody chose between them. Either the step before the deploy was skipped, or the " <>
      "organization's own version was published since and waits to be chosen. #{listed(rows)}"
  end

  defp held_message(rows) do
    "See #{@runbook}: events start the version a Binding holds and not the organization's " <>
      "newest, and nobody is recorded as having chosen it. This is no fault where the newest " <>
      "was published since and waits to be chosen. #{listed(rows)}"
  end

  defp listed(rows) do
    rows
    |> Enum.group_by(& &1.tenant, & &1.key)
    |> Enum.sort()
    |> Enum.map_join("; ", fn {tenant, keys} ->
      "organization #{tenant}: #{keys |> Enum.sort() |> Enum.join(", ")}"
    end)
  end
end
