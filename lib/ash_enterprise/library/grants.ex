defmodule AshEnterprise.Library.Grants do
  @moduledoc """
  What the Library's pages ask of the grants a reader's context already holds, to decide which
  buttons to show. Never what allows an act: that is the policies of the record written.
  """

  alias AshEnterprise.Security.ActorContext

  @doc "Whether `actor` is a person, and not an agent or the system."
  @spec person?(term()) :: boolean()
  def person?(actor) do
    context = ActorContext.for_actor(actor)
    is_binary(context.user_id) and not context.system? and is_nil(context.automation)
  end

  @doc "Whether `actor` holds `right` on `resource`, at any depth."
  @spec any?(term(), module(), atom()) :: boolean()
  def any?(actor, resource, right) do
    grant = actor |> ActorContext.for_actor() |> ActorContext.grant(resource, right)
    grant.global? or grant.basic? or MapSet.size(grant.business_unit_ids) > 0
  end
end
