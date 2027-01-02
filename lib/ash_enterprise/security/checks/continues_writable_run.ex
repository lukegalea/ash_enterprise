defmodule AshEnterprise.Security.Checks.ContinuesWritableRun do
  @moduledoc """
  Whether the actor may carry on from the run a `continue` names
  (`AshEnterprise.Execution.Run`). Both must hold:

    * a role of theirs grants `write` on that run: what its `resume` would take, at the
      depths `AshPlatform.Security.Checks.RoleGrant` reads;
    * they may read its steps (`AshEnterprise.Execution.Step`), which the continuation copies
      into a run of theirs: a role grants `read` on them, or the run is their own, whose
      steps reading is self-service.

  `continue` is a create, so the grant union answers for the new row, and a role that may only
  create runs would carry on a run it may not resume. This is a policy of that action's own,
  beside the union: both must hold.

  A right that came by sharing, or through the reporting hierarchy, does not count here: the
  person continuing a run needs a role. So someone who may `resume` a run by a share of it does
  not continue it.

  ## The steps are answered for from their run

  A step has its run's owner and tenant (`AshEnterprise.Execution.Changes.FromRun`), so the
  run answers for all of them. It names no business unit, so a grant on steps at a business
  unit's depth reaches none of them, here as when they are read.

  ## Never queries

  The run is the one the action's change read as the actor (`AshAgent.Run.Changes.Continue`),
  from the changeset, and the grants are on the actor's `AshEnterprise.Security.ActorContext`.
  With no run read, the answer is no.
  """

  use Ash.Policy.SimpleCheck

  alias AshEnterprise.Execution.Step
  alias AshEnterprise.Security.ActorContext
  alias AshPlatform.Security.Checks.SelfService

  @impl true
  def describe(_opts),
    do:
      "a role of the actor's grants write on the run being continued, and they may read its steps"

  @impl true
  def match?(actor, %{resource: resource, subject: %{context: context}}, _opts) do
    case context do
      %{ash_agent_continue: run} -> continues?(actor, resource, run)
      _no_run -> false
    end
  end

  def match?(_actor, _context, _opts), do: false

  defp continues?(actor, resource, run) do
    context = ActorContext.for_actor(actor)

    not context.system? and not is_nil(context.user_id) and
      run.organization_id == context.organization_id and
      writable?(context, resource, run) and steps_readable?(actor, context, run)
  end

  defp writable?(context, resource, run) do
    grant = ActorContext.grant(context, resource, :write)

    grant.global? or run.owning_business_unit_id in grant.business_unit_ids or
      owned?(grant, context, run)
  end

  defp steps_readable?(actor, context, run) do
    grant = ActorContext.grant(context, Step, :read)

    grant.global? or owned?(grant, context, run) or own?(actor, context, run)
  end

  defp owned?(grant, context, run),
    do: grant.basic? and run.owner_id in [context.user_id | context.team_ids]

  # As `AshPlatform.Security.Checks.SelfService` answers a read of the steps.
  defp own?(actor, context, run) do
    :read in SelfService.actions(Step) and is_nil(context.automation) and
      Map.get(actor, :lifecycle_status) == :active and run.owner_id == context.user_id
  end
end
