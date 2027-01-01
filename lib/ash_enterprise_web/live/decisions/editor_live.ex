defmodule AshEnterpriseWeb.Decisions.EditorLive do
  @moduledoc """
  The DMN decision editor, for the decision named in the route.

  The counterpart to `AshEnterpriseWeb.Bpmn.DesignerLive`, and it holds the same line: no
  compile-time key, so one module serves every decision this application ships as a baseline
  and every decision a tenant forks for itself.

  Editing happens in the tenant's own scope, which is what makes per-tenant decision logic safe
  without a second permission model — a tenant admin cannot write a definition into another
  tenant, and the platform baselines are unreachable from the web at all. Publishing a baseline
  is `mix ash_enterprise.bpmn.publish` running as a system actor against reviewed artifacts in
  `priv/dmn/`, for the reason ADR 0029 gives: a decision that governs who may approve what is a
  reviewed artifact, not a form submission.

  A key this tenant has stored nothing for opens on the platform baseline, read-only, with a
  Customize button that forks it (`AshEnterpriseWeb.Bpmn.Baselines`). Opening writes nothing.

  "Discard draft" deletes the tenant's draft through the definition's `:discard` action -- the
  same actor and authority as a save, audited like any other write, and refused for anything
  that is not a draft -- and the view falls back to the tenant's published version, the
  baseline, or the starter.
  """

  use AshDecisions.Web.EditorLive,
    domain: AshEnterprise.Decisions,
    actor: {AshEnterpriseWeb.Bpmn.Helpers, :current_actor, []},
    baseline: {AshEnterpriseWeb.Bpmn.Baselines, :decision_baseline, []},
    customize: {AshEnterpriseWeb.Bpmn.Baselines, :customize_decision, []},
    gettext: AshEnterpriseWeb.Gettext

  alias AshEnterpriseWeb.Bpmn.Helpers

  # The package draws the editor; the link to where a version is put in use is this
  # application's, as the Binding behind it is.
  defoverridable render: 1

  @impl true
  def render(assigns) do
    ~H"""
    <Helpers.versions_link kind={:decision} key={@definition_key} />
    {super(assigns)}
    """
  end
end
