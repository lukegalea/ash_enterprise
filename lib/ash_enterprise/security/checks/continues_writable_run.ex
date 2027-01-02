defmodule AshEnterprise.Security.Checks.ContinuesWritableRun do
  @moduledoc """
  Whether a role of the actor's grants `write` on the run a `continue` carries on from
  (`AshEnterprise.Execution.Run`): what its `resume` would take, at the depths
  `AshPlatform.Security.Checks.RoleGrant` reads.

  `continue` is a create, so the grant union answers for the new row, and a role that may only
  create runs would carry on a run it may not resume. This is a policy of that action's own,
  beside the union: both must hold.

  A right that came by sharing the run, or through the reporting hierarchy, does not count
  here: the person continuing it needs a role.

  ## Never queries

  The run is the one the action's change read as the actor (`AshAgent.Run.Changes.Continue`),
  from the changeset, and the grants are on the actor's `AshEnterprise.Security.ActorContext`.
  With no run read, the answer is no.
  """

  use Ash.Policy.SimpleCheck

  alias AshEnterprise.Security.ActorContext

  @impl true
  def describe(_opts), do: "a role of the actor's grants write on the run being continued"

  @impl true
  def match?(actor, %{resource: resource, subject: %{context: context}}, _opts) do
    case context do
      %{ash_agent_continue: run} -> writable?(ActorContext.for_actor(actor), resource, run)
      _no_run -> false
    end
  end

  def match?(_actor, _context, _opts), do: false

  defp writable?(%{system?: true}, _resource, _run), do: false
  defp writable?(%{user_id: nil}, _resource, _run), do: false

  defp writable?(context, resource, run) do
    grant = ActorContext.grant(context, resource, :write)

    run.organization_id == context.organization_id and
      (grant.global? or run.owning_business_unit_id in grant.business_unit_ids or
         (grant.basic? and run.owner_id in [context.user_id | context.team_ids]))
  end
end
