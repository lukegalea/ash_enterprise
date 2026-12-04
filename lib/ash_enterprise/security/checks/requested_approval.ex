defmodule AshEnterprise.Security.Checks.RequestedApproval do
  @moduledoc """
  A grant path for human tasks: **asking for something lets you see the approval
  it waits on.** A person may read the approval task of an invocation they
  requested (its `owner_id`), so they can find their own waiting request and read
  why it waits (`AshEnterprise.Execution.Approval.standing/3`), even where four
  eyes leaves them out of its candidates.

  While it waits only: once decided, its packet is read as before, by whoever's
  grants reach it. Reads only. No act: deciding stays the candidates' (`TaskCandidacy`, and the
  engine's candidacy check behind every door), so this widens what a requester
  sees of their own request and nothing about who decides it.

  False for system contexts, for a context with no person, and for an automation
  principal: the person an automation acts for reads their requests as
  themselves.

  ## Never queries

  The filter is an `exists` over the task's `requested_invocation` with the
  actor's precomputed `user_id`, part of the read's own query, as
  `InvocationApprovalCandidacy` does in the other direction.
  """

  use Ash.Policy.FilterCheck

  alias AshEnterprise.Execution.Approval
  alias AshEnterprise.Security.ActorContext

  require Ash.Expr
  import Ash.Expr, only: [expr: 1]

  @subject_type "Elixir.AshEnterprise.Execution.Invocation"

  @impl true
  def describe(_opts),
    do: "the task is the waiting approval of an invocation the actor requested"

  @impl true
  def filter(actor, authorizer, _opts) do
    context = ActorContext.for_actor(actor)

    cond do
      context.system? ->
        false

      is_nil(context.user_id) ->
        false

      not is_nil(context.automation) ->
        false

      authorizer.action.type == :read ->
        user_id = context.user_id
        key = Approval.key()

        expr(
          node_id == ^key and subject_type == ^@subject_type and status in [:open, :claimed] and
            exists(requested_invocation, owner_id == ^user_id)
        )

      true ->
        false
    end
  end
end
