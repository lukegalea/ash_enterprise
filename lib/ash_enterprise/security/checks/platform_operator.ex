defmodule AshEnterprise.Security.Checks.PlatformOperator do
  @moduledoc """
  The actor is the platform operator: who `AshEnterprise.Execution.Authority` names as one
  (`c:AshAgent.Approval.Authority.operator?/1`), and nobody else. A system actor and an
  automation principal are not.

  For a resource whose rows are nobody else's to read and which no grant opens
  (`AshEnterprise.Accounts.PlacementUnit`). Never queries: the operator's grants are on the
  actor's precomputed context.
  """

  use Ash.Policy.SimpleCheck

  alias AshEnterprise.Execution.Authority

  @impl true
  def describe(_opts), do: "the actor is the platform operator"

  @impl true
  def match?(actor, _context, _opts), do: Authority.operator?(actor)
end
