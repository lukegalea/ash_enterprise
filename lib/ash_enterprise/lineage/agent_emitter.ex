defmodule AshEnterprise.Lineage.AgentEmitter do
  @moduledoc """
  The agent runs' OpenLineage sink: the module `config :ash_agent, :open_lineage`
  names when `config :ash_enterprise, :agent_open_lineage` is true (off by default,
  matching the package's own switch, `AshAgent.OpenLineage`).

  Each event `AshAgent.OpenLineage` builds — structural names only: the run's id,
  the agent's key as the job, the run's recorded tool-call targets as datasets — goes
  to `AshEnterprise.Lineage.Transport`, so an agent run, delegated child run included,
  is a job run in the lineage store, on the Lineage app's Mermaid view and Cytoscape
  DAG, beside the platform's other lineage. A run under a mission carries one more
  structural name: a `mission` run facet whose `criteriaLock` is the digest the
  approval bound (`# GAP: the package's event builder takes no host facets —
  lukegalea/ash_agent#64; this injection is the host-side step until then, and the
  store's recorder keeps no custom facets, so the digest rides the event to an
  OpenLineage backend, not the store's rows`). The tenant is never in an event: an agent run's event carries no
  host metadata, so the store places it under the platform organization, as the
  recorder places any correlation that never sees a tenant.

  Never raises: a lineage failure must not take a run's write down with it — the
  package contains the emitter after the run's write commits, and the transport
  contains the store.
  """

  import Ecto.Query, only: [from: 2]

  require Logger

  @mission_schema_url "https://openlineage.io/spec/facets/1-0-1/CustomFacet.json"

  @doc "Hands one built event to the host transport, with the mission facet added."
  @spec emit(AshAgent.OpenLineage.event()) :: :ok
  def emit(event), do: AshEnterprise.Lineage.Transport.send(prepare(event))

  @doc false
  @spec prepare(AshAgent.OpenLineage.event()) :: AshAgent.OpenLineage.event()
  def prepare(event), do: with_mission_facet(event)

  # The criteria-lock digest a run under a mission pins: a name, not data. Read
  # directly, across tenants, by the id the event already carries; a run that cannot
  # be read (or is not under a mission) names no facet.
  defp with_mission_facet(%{"eventType" => "START", "run" => %{"runId" => run_id}} = event)
       when is_binary(run_id) do
    case criteria_lock(run_id) do
      nil ->
        event

      digest when is_binary(digest) ->
        facets = Map.put(event["run"]["facets"], "mission", mission_facet(digest))
        put_in(event, ["run", "facets"], facets)
    end
  end

  defp with_mission_facet(event), do: event

  defp mission_facet(digest),
    do: %{
      "_producer" => AshAgent.OpenLineage.producer(),
      "_schemaURL" => @mission_schema_url,
      "criteriaLock" => digest
    }

  defp criteria_lock(run_id) do
    with {:ok, uuid} <- Ecto.UUID.cast(run_id),
         %{criteria_lock: digest} <-
           AshEnterprise.Repo.one(
             from(r in "exec_agent_runs",
               where: r.id == type(^uuid, Ecto.UUID),
               select: %{criteria_lock: r.criteria_lock}
             )
           ) do
      digest
    else
      _none -> nil
    end
  rescue
    error ->
      Logger.warning(
        "agent lineage: could not read the run's criteria lock: #{inspect(error.__struct__)}"
      )

      nil
  end
end
