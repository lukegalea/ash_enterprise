defmodule AshEnterprise.Security.Checks.SlotOperator do
  @moduledoc """
  The grant path to opening a promotion slot and to its cutover acts: the platform operator,
  for the actions named in `actions:`.

  A slot (`AshEnterprise.Promotion.Slot`) belongs to no tenant and serves the whole host, so
  opening it, switching it, switching it back and releasing what it served before are the
  platform's to decide. The operator is who `AshEnterprise.Execution.Authority` names as one
  (`c:AshAgent.Approval.Authority.operator?/1`), as for an approval posture
  (`AshEnterprise.Security.Checks.PostureOperator`): an active person whose role holds the
  grant `mix ash_enterprise.platform.grant_operator` makes.

  The call has to name the operator's own tenant. The platform's tenant boundary compares
  tenants only on a resource that has one, and a slot has none, so the comparison is here.

  Never queries: the operator's grants and tenant are on the actor's precomputed
  `AshEnterprise.Security.ActorContext`.
  """

  use Ash.Policy.SimpleCheck

  alias AshEnterprise.Execution.Authority
  alias AshEnterprise.Security.ActorContext

  @impl true
  def describe(opts),
    do: "actor is the platform operator, in their own tenant, for #{inspect(opts[:actions])}"

  @impl true
  def match?(actor, %{action: %{name: name}, subject: %{tenant: tenant}}, opts),
    do: name in opts[:actions] and own_tenant?(actor, tenant) and Authority.operator?(actor)

  def match?(_actor, _context, _opts), do: false

  defp own_tenant?(_actor, nil), do: false
  defp own_tenant?(actor, tenant), do: to_string(ActorContext.tenant(actor)) == to_string(tenant)
end
