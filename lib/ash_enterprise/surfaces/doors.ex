defmodule AshEnterprise.Surfaces.Doors do
  @moduledoc """
  The doors in front of registry surfaces (`AshEnterprise.Surfaces`), one
  predicate per door, enforced by both transports: the web
  (`AshEnterpriseWeb.SurfaceDoor`, on mount) and ACP
  (`AshEnterprise.Acp.Commands`, before a route is returned, and again in
  `Console.open`).

  A door decides nothing the policies do not. Behind it every surface still
  reads as the actor; the door exists so a person without the grant is told
  so, instead of looking at an empty table — and, for the compliance
  surfaces, because the foreign `ash_compliance` resources cannot carry this
  application's policy block (ADR 0035), so the door *is* where the grant
  those policies would check gets checked.

    * `:signed_in` — any actor.
    * `:operator` — a read grant on erasure scopes, whose privileges are
      reserved to the Platform Operator
      (`AshEnterprise.Security.Privilege.operator_only?/1`).
    * `:compliance` — a read grant on `AshCompliance.Resources.Finding`, the
      exact `(role, privilege, depth)` tuple the derived catalogue creates and
      the seeded Administrator role picks up.
    * `:lineage` — a read grant on `AshEnterprise.Lineage.Run`: every
      Administrator, and any role given it as a grant row.
    * `:audit` — a read grant on `AshEnterprise.Audit.EventLog`.
    * `:builder` — the builder capability
      (`AshEnterprise.Security.Privilege.builder_capability/0`) reaches in the
      actor's precomputed context (`ActorContext.builder?/1`). It is a grant, not a
      role name: a role called "Builder" that holds none does not open it.
    * `:why` — the `ont_why` flag is on for the actor (ADR 0072). A flag offers a
      page and never authorizes it: the page reads as the actor, through the
      policies of every record it asks about.
    * `:guide` — a guide's door, which needs its journey: the reader can open
      every surface the journey's main persona acts on, or opens when it acts on
      none (`AshEnterprise.Journeys.Audience`). `AshEnterprise.Surfaces.open?/2` checks
      it; on its own, without a journey, it admits nobody.

  Reads the actor's precomputed `ActorContext` (attached once per request or
  ACP session); `ActorContext.for_actor/1` only builds one for an actor that
  arrives without it.
  """

  alias AshEnterprise.Flags
  alias AshEnterprise.Security.ActorContext

  @gates %{
    operator: AshEnterprise.Erasure.Scope,
    compliance: AshCompliance.Resources.Finding,
    lineage: AshEnterprise.Lineage.Run,
    audit: AshEnterprise.Audit.EventLog
  }

  @doc "Whether `door` is open for `actor`."
  @spec open?(AshEnterprise.Surfaces.Surface.door(), term()) :: boolean()
  def open?(_door, nil), do: false
  def open?(:signed_in, _actor), do: true
  def open?(:why, actor), do: Flags.enabled?(ActorContext.for_actor(actor), "ont_why")

  # The builder capability is a grant, never a role name
  # (`ActorContext.builder?/1`), and its own predicate because a system actor
  # bypasses grants but is not a person who builds: it opens no builder page.
  def open?(:builder, actor), do: ActorContext.builder?(actor)

  def open?(door, actor) when is_map_key(@gates, door) do
    context = ActorContext.for_actor(actor)
    grant = ActorContext.grant(context, Map.fetch!(@gates, door), :read)

    context.system? or grant.global? or grant.basic? or MapSet.size(grant.business_unit_ids) > 0
  end

  def open?(_unknown, _actor), do: false

  @doc "Who a door admits, as the end of a sentence (`\"… is for <audience>.\"`)."
  @spec audience(AshEnterprise.Surfaces.Surface.door()) :: String.t()
  def audience(:operator), do: "the platform operator"
  def audience(:compliance), do: "people with a compliance grant"
  def audience(:lineage), do: "people with a lineage grant"
  def audience(:audit), do: "people with an audit grant"
  def audience(:builder), do: "people with the builder capability"
  def audience(:why), do: "people who have it turned on"
  def audience(:guide), do: "people who can open the surfaces it acts on"
  def audience(_door), do: "signed-in people"
end
