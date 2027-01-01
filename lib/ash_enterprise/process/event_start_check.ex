defmodule AshEnterprise.Process.EventStartCheck do
  @moduledoc """
  At every boot, says which organizations' events start the platform's process although the
  organization published one of its own and nobody chose between them.

  That is what a deploy leaves behind when it skipped the step that holds every organization at
  the version its events start (`AshEnterprise.Process.EventStarts`): the dispatch records a
  start like any other, so nothing else would say it. This runs the same comparison as that
  step's check and logs one error with the organization ids, the keys and the runbook.

  ## What it says nothing about

    * A key with a Binding, whoever wrote it: a person, a release, or the step. Once an
      organization holds a version, publishing a later one is a difference to the step's check
      and not a fault.
    * A key the organization published nothing under. Its events start the platform's process,
      which is what following a baseline is.
    * A decision route whose processes cannot be read from its table: no key could be named. The
      step's own check lists it.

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
    rows = EventStarts.replaced(report.())
    if rows != [], do: Logger.error(message(rows))
    {:ok, rows}
  rescue
    # The struct's name only: a database error can carry the values of a query.
    error -> failed(inspect(error.__struct__))
  catch
    kind, _reason -> failed(to_string(kind))
  end

  defp failed(what) do
    Logger.warning(
      "could not compare the process versions events start (#{what}). See #{@runbook}"
    )

    :error
  end

  defp message(rows) do
    keys =
      rows
      |> Enum.group_by(& &1.tenant, & &1.key)
      |> Enum.sort()
      |> Enum.map_join("; ", fn {tenant, keys} ->
        "organization #{tenant}: #{keys |> Enum.sort() |> Enum.join(", ")}"
      end)

    "events start the platform's process where the organization published its own and nobody " <>
      "chose between them. #{keys}. Either the step before the deploy was skipped, or the " <>
      "organization's own version was published since and waits to be chosen. See #{@runbook}"
  end
end
