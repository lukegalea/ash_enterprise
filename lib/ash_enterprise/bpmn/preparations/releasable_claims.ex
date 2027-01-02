defmodule AshEnterprise.Bpmn.Preparations.ReleasableClaims do
  @moduledoc """
  Narrows a task read to the claims the actor may free (`HumanTask.to_release`, which
  `HumanTask.release_claim` reads its task through, inside its transaction).

  Three things, all asked now:

    * the task is claimed, and whoever holds it no longer qualifies for it
      (`AshEnterprise.Process.CandidateStanding.standing/3`): a claim whose holder may still
      decide is nobody's to free. This host's answer to the engine is the same for the question and
      for the act, also for a holder whose candidate row is gone or whose team changed since
      their session began, so "no longer qualifies" here is a completion refused there. A
      question that could not be asked is no answer, and the claim stays;
    * the actor is another of its candidates and qualifies, or holds a role that assigns tasks
      (`:assign` on `HumanTask` across the organization, as Administrators do);
    * the task does not exclude the actor, as written on it or as its step answers today. A requester never frees the way for their own request.

  It narrows and never widens: which tasks the actor may read is the policies' answer
  (`AshEnterprise.Security.Checks.TaskRelease`, or a role's read of every task).

  The claimed tasks are read as the system and each is asked about in turn. Claims are few: a
  person claims what they are working on.
  """

  use Ash.Resource.Preparation

  require Ash.Query

  alias AshBpmn.Candidacy
  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Process.CandidateStanding
  alias AshEnterprise.Security.ActorContext

  @impl true
  def prepare(query, _opts, %{actor: actor, tenant: tenant}) do
    context = ActorContext.for_actor(actor)

    ids =
      if person?(context) and not is_nil(tenant),
        do: releasable(context, tenant, Ash.Query.get_argument(query, :task_id)),
        else: []

    Ash.Query.filter(query, id in ^ids)
  end

  defp person?(context),
    do: not context.system? and not is_nil(context.user_id) and is_nil(context.automation)

  defp releasable(context, tenant, task_id) do
    principals = %{user_id: context.user_id, team_ids: context.team_ids}
    assigns? = ActorContext.grant(context, inspect(HumanTask), :assign).global?

    for task <- claimed(principals, assigns?, tenant, task_id),
        not Candidacy.excluded?(task, principals),
        CandidateStanding.standing(task, holder(task), :complete) == :refused,
        frees?(task, %{type: :user, id: context.user_id}, assigns?),
        do: task.id
  end

  # `standing/3` asks a candidate about today's exclusions itself.
  defp frees?(task, person, assigns?) do
    (assigns? and CandidateStanding.admits?(task, person)) or
      CandidateStanding.qualifies?(task, person, :claim)
  end

  defp claimed(principals, assigns?, tenant, task_id) do
    HumanTask
    |> Ash.Query.filter(status == :claimed)
    |> then(&if(task_id, do: Ash.Query.filter(&1, id == ^task_id), else: &1))
    |> then(
      &if(assigns?,
        do: &1,
        else: Ash.Query.filter(&1, exists(candidates, ^Candidacy.row_names(principals)))
      )
    )
    |> Ash.read!(authorize?: false, tenant: tenant)
  end

  defp holder(task), do: %{type: task.assignee_type, id: task.assignee_id}
end
