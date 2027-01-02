defmodule AshEnterpriseWeb.FailedStepTest do
  @moduledoc """
  A service task that fails: on a host that encrypts these fields, an error is named by its
  type. The person who may open the process finds the named error in the Explorer, by the
  correlation id a span carries too, and the person who acts gets theirs in full.
  """

  # async: false: it reads the node's spans.
  use AshEnterpriseWeb.ConnCase, async: false
  use AshEnterpriseWeb.LiveSettled

  import AshEnterprise.Test.RefusedWrite

  require Ash.Query

  alias AshBpmn.Runtime.AdvanceWorker
  alias AshEnterprise.Bpmn.ProcessEvent
  alias AshEnterprise.{Credentialing, Execution}
  alias AshEnterprise.Platform.{Correlation, NamedError, SystemActor}
  alias AshEnterprise.Process.ActionInvoker
  alias AshEnterprise.Security.{AccessRequest, Role}
  alias AshEnterprise.Test.Execution.{Authority, Runs}
  alias AshEnterprise.Test.Process.EvidenceChecks

  @moduletag evidence: true

  defp xml(action, inputs \\ "") do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL" xmlns:ash="https://github.com/lukegalea/ash_bpmn/ns" id="D1" targetNamespace="https://github.com/lukegalea/ash_bpmn/ns">
      <bpmn2:process id="P1" name="P" isExecutable="true">
        <bpmn2:startEvent id="Start"><bpmn2:outgoing>F1</bpmn2:outgoing></bpmn2:startEvent>
        <bpmn2:serviceTask id="Work" name="Work"><bpmn2:extensionElements><ash:taskConfig action="#{action}"/>#{inputs}</bpmn2:extensionElements>
          <bpmn2:incoming>F1</bpmn2:incoming><bpmn2:outgoing>F2</bpmn2:outgoing></bpmn2:serviceTask>
        <bpmn2:endEvent id="End"><bpmn2:incoming>F2</bpmn2:incoming></bpmn2:endEvent>
        <bpmn2:sequenceFlow id="F1" sourceRef="Start" targetRef="Work"/><bpmn2:sequenceFlow id="F2" sourceRef="Work" targetRef="End"/>
      </bpmn2:process>
    </bpmn2:definitions>
    """
  end

  # Starts the process, whose job fails once, and runs the job's last attempt.
  defp fail!(clinic, definition) do
    {_started, log, spans} = watch(fn -> EvidenceChecks.start!(clinic, definition) end)
    instance = EvidenceChecks.instance!(clinic, definition)
    [token] = EvidenceChecks.tokens_at(clinic, instance, "Work")
    retry = fn n -> EvidenceChecks.retry_job(clinic, instance, token, n) end

    # An attempt that is not the last raises.
    {{:raised, kept}, again, more} = watch(fn -> AdvanceWorker.perform(retry.(2)) end)
    {_given_up, last, _spans} = watch(fn -> AdvanceWorker.perform(retry.(20)) end)

    refute_quoted([log, spans, kept, again, more, last])
    # What `ash_agent` named already keeps its type only; the query's span has the code.
    assert Exception.message(kept) =~ "#NamedError<"
    assert Exception.message(kept) =~ "AshEnterprise.Execution."
    assert_named([spans ++ more])

    instance = EvidenceChecks.instance!(clinic, definition)
    assert instance.status == :failed

    events =
      ProcessEvent
      |> Ash.Query.filter(instance_id == ^instance.id)
      |> Ash.read!(tenant: clinic.tenant, authorize?: false)

    refute_quoted([Enum.map(events, & &1.data)])
    event = Enum.find(events, &(&1.kind == :action_failed))
    assert NamedError.said(event.data["error"]) =~ "AshEnterprise.Execution."
    %{instance: instance, event: event, spans: spans ++ more}
  end

  for {what, operation} <- [{"asked for", "INSERT"}, {"run", "UPDATE"}] do
    test "an invocation that cannot be #{what}" do
      clinic = EvidenceChecks.clinic!()
      EvidenceChecks.file_document!(clinic, :certificate)
      definition = EvidenceChecks.publish!(clinic, xml("check_licence_documents"))
      refuse!("exec_invocations", unquote(operation))
      fail!(clinic, definition)
    end
  end

  test "an agent run that cannot be started" do
    Runs.in_zone!()
    clinic = Runs.clinic!()
    Runs.published!(clinic)
    Authority.start_grant!(clinic.admin, clinic.admin, Runs.agent())

    inputs =
      ~s(<ash:inputs><ash:input name="agent" from="&quot;#{Runs.agent()}&quot;"/>) <>
        ~s(<ash:input name="input" from="&quot;#{content()}: take it&quot;"/></ash:inputs>)

    clinic = %{admin: clinic.admin, tenant: clinic.tenant, credential: credential!(clinic)}
    definition = EvidenceChecks.publish!(clinic, xml("start_agent_run", inputs))
    refuse!("exec_agent_runs", "INSERT")
    fail!(clinic, definition)
  end

  test "an action run as the process, which raises" do
    clinic = EvidenceChecks.clinic!()
    as_admin = [actor: clinic.admin.actor, tenant: clinic.tenant]
    request = access_request!(clinic)
    refuse!("access_requests", "UPDATE")

    {result, log, spans} =
      watch(fn ->
        ActionInvoker.invoke("reject_request", %{subject: request, tenant: clinic.tenant})
      end)

    assert {:error, %NamedError{}} = result
    refute_quoted([result, log])
    assert_named([inspect(result), spans])

    # Whoever calls it gets it in full.
    {{:raised, error}, _log, _spans} =
      watch(fn -> AccessRequest.reject!(request, [authorize?: false] ++ as_admin) end)

    assert Exception.message(error) =~ content()
  end

  test "is found by the person who may open the process, from the span's correlation id", %{
    conn: conn
  } do
    clinic = EvidenceChecks.clinic!(builder?: true)
    definition = EvidenceChecks.publish!(clinic, xml("check_licence_documents"))
    refuse!("exec_invocations", "INSERT")
    correlation_id = Ash.UUID.generate()

    %{event: event, instance: instance, spans: spans} =
      Correlation.with_correlation(correlation_id, fn -> fail!(clinic, definition) end)

    failed = Enum.filter(spans, &(everything(&1) =~ "P0001"))
    assert failed != []
    for span <- failed, do: assert(everything(span) =~ correlation_id)

    {:ok, %{entries: entries}} =
      Execution.trace(%{correlation_id: correlation_id},
        actor: clinic.admin.actor,
        tenant: clinic.tenant
      )

    refs = Enum.map(entries, & &1.source_ref)
    assert "process_instance:#{instance.id}" in refs
    assert "process_event:#{event.id}" in refs

    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(clinic.admin.user)
    conn = conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session("user_token", token)

    {:ok, view, _html} =
      live(
        conn,
        ~p"/app/explorer?#{%{correlation_id: correlation_id, selected: "process_event:#{event.id}"}}"
      )

    html = render(view)
    assert html =~ "action_failed"
    assert html =~ "max_attempts_exceeded"
    assert html =~ "Postgrex.Error"
    assert html =~ "P0001"
    assert html =~ "AshEnterprise.Execution.Invocation"
    refute html =~ content()

    # Only a name is shown.
    AshEnterprise.Repo.query!("UPDATE bpmn_process_events SET data = $1 WHERE id = $2", [
      %{"reason" => "max_attempts_exceeded", "error" => "failed: #{content()}"},
      Ecto.UUID.dump!(event.id)
    ])

    {:ok, view, _html} =
      live(
        conn,
        ~p"/app/explorer?#{%{correlation_id: correlation_id, selected: "process_event:#{event.id}"}}"
      )

    html = render(view)
    assert html =~ "max_attempts_exceeded"
    refute html =~ content()
  end

  defp access_request!(clinic) do
    role =
      Ash.create!(Role, %{name: "Report Reader"},
        actor: SystemActor.seed(),
        tenant: clinic.tenant
      )

    AccessRequest.submit!(
      %{
        justification: "SYNTHETIC: to run the quarterly compliance report for my region.",
        requested_role_tier: :standard,
        requested_role_id: role.id,
        scoping_business_unit_id: clinic.admin.user.owning_business_unit_id
      },
      actor: clinic.admin.actor,
      tenant: clinic.tenant
    )
  end

  defp credential!(clinic) do
    as_admin = [actor: clinic.admin.actor, tenant: clinic.tenant]
    registered = Credentialing.register_clinic!("Synthetic clinic", as_admin)

    clinician =
      Credentialing.register_clinician!(
        %{
          first_name: "Ada",
          last_name: "Synthetic",
          job_title: "Practice nurse",
          clinic_id: registered.id
        },
        as_admin
      )

    Credentialing.record_credential!(
      %{
        kind: :licence,
        number: "DEMO-RN-77",
        expires_on: Date.add(Date.utc_today(), 365),
        clinician_id: clinician.id
      },
      as_admin
    )
  end
end
