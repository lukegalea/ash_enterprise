defmodule AshEnterprise.Security.Checks.TaskRelease do
  @moduledoc """
  A grant path for human tasks: **a candidate of a task may free it from a holder who no longer
  qualifies.** Once somebody claims a task its other candidates no longer read it
  (`AshEnterprise.Security.Checks.TaskCandidacy`), and a holder who stopped qualifying can
  neither decide it nor hand it on.

    * **The read** the resource names in `read:` (`HumanTask.to_release`): claimed tasks a
      candidate row names the actor, or one of their teams, for, unless the task excludes them.
      The read itself keeps only those somebody may free
      (`AshEnterprise.Bpmn.Preparations.ReleasableClaims`).
    * **The acts** in `acts:` (`HumanTask.release_claim`), for a person. A generic action names
      no row, so the grant cannot be narrower than that; the act reads its task through that
      read, as the actor, so passing here is never enough on its own to free anything.

  Every other read and act is as before: this adds nothing to who may decide a task, and a
  requester the task excludes gets nothing from it. False for system contexts, for a context
  with no person, and for an automation principal.

  ## Never queries

  The filter is an `exists` over the task's candidate rows with the actor's precomputed user and
  team ids, part of the read's own query, as in `AshEnterprise.Security.Checks.RequestedApproval`.
  """

  use Ash.Policy.FilterCheck

  alias AshEnterprise.Security.ActorContext

  require Ash.Expr
  import Ash.Expr, only: [expr: 1]

  @impl true
  def describe(opts) do
    "the task is claimed and the actor is another of its candidates, in #{inspect(opts[:read])}; " <>
      "#{Enum.map_join(Keyword.get(opts, :acts, []), ", ", &inspect/1)} for a person"
  end

  @impl true
  def filter(actor, %{action: action}, opts) do
    context = ActorContext.for_actor(actor)

    cond do
      context.system? or is_nil(context.user_id) or not is_nil(context.automation) -> false
      action.type == :read and action.name == opts[:read] -> claimed_by_another(context)
      action.type == :action -> action.name in Keyword.get(opts, :acts, [])
      true -> false
    end
  end

  defp claimed_by_another(%{user_id: user_id, team_ids: team_ids}) do
    principals = %{user_id: user_id, team_ids: team_ids}
    ids = AshBpmn.Candidacy.ids(principals)

    expr(
      status == :claimed and
        not fragment("? && ?", excluded_principal_ids, type(^ids, {:array, :uuid})) and
        exists(candidates, ^AshBpmn.Candidacy.row_names(principals))
    )
  end
end
