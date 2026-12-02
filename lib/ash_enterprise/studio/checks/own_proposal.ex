defmodule AshEnterprise.Studio.Checks.OwnProposal do
  @moduledoc """
  A grant path on `AshEnterprise.Studio.Proposal` (`extra_grants:`): a person reads the
  proposals they submitted (`submitted_by_id` is the actor), with no role. Reads only;
  every other action contributes nothing here. Additive, like every grant path.

  ## Never queries

  The actor's id is on its precomputed context.
  """

  use Ash.Policy.FilterCheck

  alias AshEnterprise.Security.ActorContext

  require Ash.Expr
  import Ash.Expr, only: [expr: 1]

  @impl true
  def describe(_opts), do: "the actor submitted the proposal (reads only)"

  @impl true
  def filter(actor, %{action: %{type: :read}}, _opts) do
    case ActorContext.for_actor(actor) do
      %{system?: true} -> false
      %{automation: automation} when not is_nil(automation) -> false
      %{user_id: nil} -> false
      %{user_id: user_id} -> expr(submitted_by_id == ^user_id)
    end
  end

  def filter(_actor, _authorizer, _opts), do: false
end
