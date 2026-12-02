defmodule AshEnterprise.Studio.Checks.SurfaceAudience do
  @moduledoc """
  A grant path on `AshEnterprise.Studio.PublishedSurface` (`extra_grants:`): a person
  reads a published surface shown to them, with no role grant on the resource. Shown to
  them means its `audience` is empty (every member), or names a role they hold
  (`ActorContext.role_ids`, directly or through a team). Reads only; every other action
  contributes nothing here. Additive, like every grant path.

  An active person in their own tenant only: the tenant boundary refuses another
  tenant's call before this runs, and an automation principal or a system actor is
  never admitted here.

  ## Never queries

  The roles are on the actor's precomputed context.
  """

  use Ash.Policy.FilterCheck

  alias AshEnterprise.Security.ActorContext

  require Ash.Expr
  import Ash.Expr, only: [expr: 1]

  @impl true
  def describe(_opts), do: "the surface is shown to every member, or to a role the actor holds"

  @impl true
  def filter(actor, %{action: %{type: :read}}, _opts) do
    case ActorContext.for_actor(actor) do
      %{system?: true} ->
        false

      %{automation: automation} when not is_nil(automation) ->
        false

      %{user_id: nil} ->
        false

      %{role_ids: []} ->
        expr(audience == [])

      %{role_ids: role_ids} ->
        expr(audience == [] or fragment("? && ?", audience, type(^role_ids, {:array, :uuid})))
    end
  end

  def filter(_actor, _authorizer, _opts), do: false
end
