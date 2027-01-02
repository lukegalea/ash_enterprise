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

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog

  require Ash.Query

  alias AshAgent.Invocation.Target
  alias AshEnterprise.Assistant.{Agent, Ask}
  alias AshEnterprise.Bpmn.HumanTask
  alias AshEnterprise.Execution.{AgentDriftCheck, AgentVersion, Invocation}
  alias AshEnterprise.Execution.Changes.SealingScope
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

  # An approval recorded before the approval postures (2026-11-12) kept the basis of the
  # rule they replaced, which the attribute no longer takes, so a read of the whole row
  # raises. The value is written in two parts: whole, it could come to exist as an atom
  # here, and the read would then pass.
  test "a publish approved on a basis this build no longer has does not stop the check", ctx do
    write_unreadable_basis!(ctx)
    F.drifted!(ctx.version)

    assert AgentDriftCheck.check(Agent, ctx.tenant) == {:requested, "requested"}
    assert [request] = waiting(ctx)
    assert request.executing_principal.id == ctx.user.id
  end

  describe "a check that fails" do
    test "on the version in force is an error, not a tenant with none", ctx do
      from(v in "exec_agent_versions",
        where: v.id == type(^ctx.version.id, Ecto.UUID),
        update: [set: [authority: ^%{"type" => "SYNTHETIC-CONTENT"}]]
      )
      |> AshEnterprise.Repo.update_all([])

      log = failed_log(ctx)

      assert log =~ "failed at version_in_force"
      assert log =~ "on authority"
      refute log =~ "SYNTHETIC-CONTENT"
    end

    test "on the person is an error, not a version nobody asked for", ctx do
      F.drifted!(ctx.version)

      # Joined from its parts: whole, it could come to exist as an atom, and then load.
      status = Enum.join(["synthetic", "content"], "_")

      from(u in "users",
        where: u.id == type(^ctx.user.id, Ecto.UUID),
        update: [set: [lifecycle_status: ^status]]
      )
      |> AshEnterprise.Repo.update_all([])

      log = failed_log(ctx)

      assert log =~ "failed at requester"
      assert log =~ "on lifecycle_status"
      refute log =~ status
    end

    test "on a stored value says the step, the error, the field and the read", ctx do
      F.drifted!(ctx.version)

      from(i in "exec_invocations",
        where: i.organization_id == type(^ctx.tenant, Ecto.UUID),
        update: [set: [executing_principal: ^%{"type" => "SYNTHETIC-CONTENT"}]]
      )
      |> AshEnterprise.Repo.update_all([])

      log = failed_log(ctx)

      assert log =~ "failed at requester: unknown error"
      assert log =~ "(ArgumentError) on executing_principal"
      assert log =~ "AshEnterprise.Execution.Invocation.read"
      refute log =~ "SYNTHETIC-CONTENT"
    end

    test "because the requester may no longer ask says it was forbidden, and what", ctx do
      F.drifted!(ctx.version)

      AshEnterprise.Security.UserRole
      |> Ash.Query.filter(user_id == ^ctx.user.id)
      |> Ash.read!(authorize?: false, tenant: ctx.tenant)
      |> Enum.each(&Ash.destroy!(&1, authorize?: false, tenant: ctx.tenant))

      log = failed_log(ctx)

      assert log =~ "failed at request: forbidden error, Ash.Error.Forbidden.Policy"
      assert log =~ "AshEnterprise.Execution.AgentVersion.enable_from_code"
      refute log =~ ctx.user.id
      refute log =~ "Policy Breakdown"
    end

    test "on an invalid request names its field, never its message", ctx do
      F.drifted!(ctx.version)
      ref = SealingScope.scope_ref(ctx.user.id)

      from(s in AshEnterprise.Erasure.Scope, where: s.ref == ^ref)
      |> AshEnterprise.Repo.update_all(set: [status: :shredded])

      log = failed_log(ctx)

      assert log =~ "failed at request: invalid error"
      assert log =~ "on erasure_scope_id"
      assert log =~ "AshEnterprise.Execution.Invocation.request"
      refute log =~ "shredded"
    end
  end

  describe "Failure" do
    alias AshEnterprise.Execution.AgentDriftCheck.Failure

    test "never carries a message, a value or an input's own name" do
      error =
        Ash.Error.to_error_class([
          Ash.Error.Changes.InvalidAttribute.exception(
            field: :label,
            value: "SECRET-value",
            message: "SECRET-message"
          ),
          Ash.Error.Invalid.NoSuchInput.exception(input: "SECRET-input"),
          Ash.Error.Unknown.UnknownError.exception(
            error: "** (SECRET.Name) for field :secret_field in %Secret{"
          )
        ])

      text = :fork |> Failure.new(error) |> Failure.describe()

      assert text =~ "InvalidAttribute on label"
      assert text =~ "NoSuchInput"
      refute text =~ ~r/secret/i
    end

    test "takes an exception that is no Ash error, and a term that is no exception" do
      assert :requester |> Failure.new(%RuntimeError{message: "SECRET"}) |> Failure.describe() ==
               "requester: RuntimeError"

      assert :request |> Failure.new({:refused, "SECRET"}) |> Failure.describe() ==
               "request: an error that is no exception"
    end
  end

  defp write_unreadable_basis!(ctx) do
    basis = Enum.join(["sole", "administrator"], "_")

    {1, _} =
      from(i in "exec_invocations",
        where: i.organization_id == type(^ctx.tenant, Ecto.UUID) and i.status == "succeeded",
        update: [set: [approval_basis: ^basis]]
      )
      |> AshEnterprise.Repo.update_all([])
  end

  # What `run/0` logs about `ctx`'s tenant, whose check must fail.
  defp failed_log(ctx) do
    {results, log} = with_log(fn -> AgentDriftCheck.run() end)
    assert {_, "assistant", {:error, _}} = List.keyfind(results, ctx.tenant, 0)
    assert waiting(ctx) == []
    log |> String.split("\n") |> Enum.find(&(&1 =~ ctx.tenant))
  end
end
