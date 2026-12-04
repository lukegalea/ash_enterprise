defmodule AshEnterprise.Execution.Missions.AgentRuns do
  @moduledoc """
  This application's agent runs as `ash_acceptance` evidence (ADR 0089): the
  `AshAcceptance.AgentRun.Source` over `AshEnterprise.Execution.Run`, its
  `AshEnterprise.Execution.Step` rows, its `AshEnterprise.Execution.Invocation` rows and
  the audit log (`AshEnterprise.Audit.EventLog`).

  The run, its steps and its invocations go through `AshAcceptance.AgentRun.Records`,
  which reads them by field name. What the rows do not hold is added here:

    * `answer`: the run's `output` as cast (`%{"value" => value}`), read through its
      sealing;
    * `records`: what the run wrote, from the audit log: every event under the
      correlation id of the run or of one of its invocations whose resource and action are
      the target of one of the run's invocations that succeeded. The machinery's own
      writes (the run, its steps and invocations) are never targets, so they are not
      counted;
    * `tool_calls`' `target`: an invocation names a call's target, and a call with none
      (an in-loop read) keeps the name the model called it, which is what a criterion
      names it by (`AshEnterprise.Quality.Criteria`).

  Every read is the job runner's (`SystemActor.oban/0`), in the run's tenant: a source
  reads, it never writes, and never runs a check (`AshAcceptance.AgentRun.Source`).

  `evidence/2` takes a run already read. With `output:` it reads the run as the
  done-condition sees its final answer: completed, with that answer
  (`AshAgent.Mission.DoneCondition`).
  """

  @behaviour AshAcceptance.AgentRun.Source

  require Ash.Query

  alias AshAcceptance.AgentRun.Records
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Execution
  alias AshEnterprise.Platform.SystemActor

  @impl true
  def fetch(run_id, opts) do
    case Execution.get_agent_run(run_id, load: [:output], tenant: opts[:tenant], actor: oban()) do
      {:ok, run} -> evidence(run, opts)
      {:error, error} -> {:error, error}
    end
  end

  @doc """
  The evidence of `run` (an `AshEnterprise.Execution.Run`, its `output` loaded unless
  `output:` is given). Options: `:tenant` (default the run's), `:output` (read the run as
  completed with this answer), `:checks`, `:changes`, `:tree`, `:refs` and `:locale`, as
  `AshAcceptance.AgentRun` names them.
  """
  @spec evidence(map(), keyword()) :: {:ok, AshAcceptance.AgentRun.t()} | {:error, term()}
  def evidence(run, opts) do
    tenant = opts[:tenant] || run.organization_id
    read = [tenant: tenant, actor: oban()]

    steps = Execution.list_agent_steps!([query: [filter: [run_id: run.id]]] ++ read)

    invocations =
      Execution.list_invocations!([query: [filter: [run_id: run.id]], load: [:args]] ++ read)

    {status, output} =
      case Keyword.fetch(opts, :output) do
        {:ok, output} -> {:completed, output}
        :error -> {run.status, run.output}
      end

    Records.from_records(
      %{
        id: run.id,
        agent_key: run.agent_key,
        agent_version_id: run.agent_version_id,
        status: status,
        step_count: run.step_count,
        error_code: run.error_code,
        blocked_on: run.blocked_on
      },
      steps,
      Enum.map(invocations, &invocation/1),
      [
        answer: answer(output),
        records: records(run, invocations, tenant),
        tree: opts[:tree],
        checks: opts[:checks],
        changes: opts[:changes],
        refs: opts[:refs],
        locale: opts[:locale]
      ]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    )
  end

  defp invocation(row) do
    %{
      tool_call_id: row.tool_call_id,
      step_seq: row.step_seq,
      target: row.target,
      args: row.args,
      approval_mode: row.approval_mode,
      status: row.status
    }
  end

  defp answer(%{"value" => value}), do: value
  defp answer(_none), do: nil

  # What the run wrote: the audited writes under its correlation ids that its own
  # succeeded invocations' targets made.
  defp records(run, invocations, tenant) do
    targets =
      for %{status: :succeeded, target: target} <- invocations, into: MapSet.new(), do: target

    correlations =
      [run.correlation_id | Enum.map(invocations, & &1.correlation_id)]
      |> Enum.flat_map(&uuid/1)
      |> Enum.uniq()

    if MapSet.size(targets) == 0 or correlations == [] do
      []
    else
      EventLog
      |> Ash.Query.filter(correlation_id in ^correlations)
      |> Ash.Query.filter(action_type in [:create, :update, :destroy])
      |> Ash.Query.sort(sequence: :asc)
      |> Ash.read!(tenant: tenant, actor: oban())
      |> Enum.map(&record/1)
      |> Enum.filter(&MapSet.member?(targets, &1["resource"] <> "." <> &1["action"]))
    end
  end

  defp record(event) do
    %{
      "resource" => name(event.resource),
      "id" => to_string(event.record_id),
      "action" => to_string(event.action)
    }
  end

  defp uuid(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> [uuid]
      :error -> []
    end
  end

  defp uuid(_none), do: []

  defp name(resource) when is_atom(resource), do: inspect(resource)
  defp name(resource), do: to_string(resource)

  defp oban, do: SystemActor.oban()
end
