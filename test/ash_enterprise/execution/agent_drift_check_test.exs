defmodule AshEnterprise.Execution.AgentDriftCheckTest do
  @moduledoc """
  The boot check (issue #665): a tenant whose published assistant this build's tools no
  longer match gets one request to publish a new version, made as the person who asked
  for the version in force, and waiting in the approvers' queue; a second check asks
  nothing new; a tenant that matches, or has no assistant, gets nothing. Synthetic
  tenants only.
  """

  # Serial: `AssistantFixtures.in_zone!/1` writes the in-zone model into the application
  # environment (`:ai`, `ZoneAdmission`, `AgentRuntime`), which is global to the node.
  use AshEnterprise.DataCase, async: false

  require Ash.Query

  alias AshAgent.Invocation.Target
  alias AshEnterprise.Assistant.{Agent, Ask}
  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Execution.{AgentDriftCheck, AgentVersion, Invocation}
  alias AshEnterprise.Test.AssistantFixtures, as: F

  setup do
    F.in_zone!()
    ctx = F.tenant!()
    Map.put(ctx, :version, F.published!(ctx))
  end

  defp waiting(ctx) do
    target = Target.name(AgentVersion, :apply_publish)

    Invocation
    |> Ash.Query.filter(target == ^target and status == :awaiting_approval)
    |> Ash.read!(authorize?: false, tenant: ctx.tenant)
  end

  test "a tenant whose assistant matches this build gets nothing", ctx do
    assert AgentDriftCheck.check(Agent, ctx.tenant) == :current
    assert waiting(ctx) == []
    assert Ask.republish_url(F.opts(ctx)) == nil
  end

  test "a tenant with no published assistant gets nothing" do
    other = F.tenant!()

    assert AgentDriftCheck.check(Agent, other.tenant) == :none
    assert waiting(other) == []
  end

  test "a drifted tenant gets exactly one request, as the person who asked before", ctx do
    # Another administrator, there when the request opens: its approvers are fixed then.
    approver = F.colleague!(ctx, admin?: true)
    F.drifted!(ctx.version)

    assert AgentDriftCheck.check(Agent, ctx.tenant) == {:requested, "requested"}
    assert AgentDriftCheck.check(Agent, ctx.tenant) == {:requested, "already_requested"}

    assert [request] = waiting(ctx)
    assert request.executing_principal.id == ctx.user.id

    # The new version waits as a draft; runs keep refusing until it is approved.
    assert {:ok, %{version: 1}} =
             AshEnterprise.Execution.latest_published_agent_version(Agent.key(),
               authorize?: false,
               tenant: ctx.tenant
             )

    task = Ash.load!(request, :approval_task, authorize?: false).approval_task
    assert Ask.republish_url(F.opts(ctx)) =~ "/app/r/approvals/#{task.id}"

    # It waits in the other administrator's approvals queue (`/app/approvals`).
    awaiting =
      HumanTask
      |> Ash.Query.for_read(:awaiting_me_newest, %{}, F.opts(approver))
      |> Ash.read!()
      |> Enum.map(& &1.id)

    assert task.id in awaiting
  end

  test "a drifted tenant whose requester has left gets no request", ctx do
    F.drifted!(ctx.version)

    other_admin = F.colleague!(ctx, admin?: true)

    ctx.user
    |> Ash.Changeset.for_update(:deactivate, %{}, actor: other_admin.actor)
    |> Ash.update!()

    assert AgentDriftCheck.check(Agent, ctx.tenant) == {:skipped, :requester_inactive}
    assert waiting(ctx) == []
  end
end
