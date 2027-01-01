defmodule Mix.Tasks.AshEnterprise.Bpmn.EventStarts do
  @shortdoc "Holds each tenant at the process versions its events start today"

  @moduledoc """
  The one-time step before the process engine asks the definition loader what an event starts
  (`AshEnterprise.Process.EventStarts`).

      mix ash_enterprise.bpmn.event_starts                         # report, writes nothing
      mix ash_enterprise.bpmn.event_starts --apply                 # write the Bindings
      mix ash_enterprise.bpmn.event_starts --check                 # compare, writes nothing
      mix ash_enterprise.bpmn.event_starts --rollback ID --rollback ID

  Exits non-zero when `--apply` refuses or stops, `--check` finds a difference nobody
  chose, or
  `--rollback` keeps a row. A release runs the same through `AshEnterprise.Release`.
  """

  use Mix.Task

  alias AshEnterprise.Release

  @requirements ["app.config"]

  @switches [apply: :boolean, check: :boolean, rollback: :keep]

  @impl Mix.Task
  def run(argv) do
    {opts, rest} = OptionParser.parse!(argv, strict: @switches)
    ids = Keyword.get_values(opts, :rollback)

    case {rest, opts |> Keyword.keys() |> Enum.uniq()} do
      {[], []} ->
        Release.bind_event_starts(halt?: false)

      {[], [:apply]} ->
        Release.bind_event_starts(apply: opts[:apply], halt?: false) |> applied()

      {[], [:check]} ->
        Release.check_event_starts(halt?: false) |> exit_unless([])

      {[], [:rollback]} ->
        Release.rollback_event_starts(ids, halt?: false).kept |> exit_unless([])

      _other ->
        Mix.raise("give one of --apply, --check or --rollback ID, or nothing to report")
    end

    :ok
  end

  defp applied(result) when is_tuple(result) and elem(result, 0) != :ok, do: failed()
  defp applied(_written_or_reported), do: :ok

  defp exit_unless(value, value), do: :ok
  defp exit_unless(_value, _expected), do: failed()

  defp failed, do: exit({:shutdown, 1})
end
