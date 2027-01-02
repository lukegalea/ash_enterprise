defmodule AshEnterprise.Process.EventStartCheckTest do
  @moduledoc """
  The boot check for a deploy that skipped the step before it: an organization's own process
  that its events no longer start is logged, and nothing anybody chose is. SYNTHETIC data only.
  """

  # Serial: the platform organization's id is kept in :persistent_term, and the log is read.
  use AshEnterprise.DataCase, async: false

  import ExUnit.CaptureLog

  alias AshEnterprise.Bpmn.{Definition, Subscription}
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.Process.{Binding, EventStartCheck, EventStarts, Resolver}
  alias AshEnterprise.Test.Execution.{Releases, Runs}
  alias ScopedEnv.Test, as: Env

  setup do
    platform = Seeder.seed_platform_organization()
    Resolver.forget_platform_tenant()
    on_exit(&Resolver.forget_platform_tenant/0)
    %{platform: platform.id, tenant: organization!()}
  end

  test "one error names the organizations, their keys and the runbook", ctx do
    other = organization!()

    for {tenant, key} <- [{ctx.tenant, "b.differs"}, {ctx.tenant, "a.differs"}, {other, "c.same"}] do
      publish!(key, ctx.platform, if(key == "c.same", do: "Plain", else: "Theirs"))
      publish!(key, tenant)
      subscribe!(tenant, key)
    end

    log =
      capture_log([level: :warning], fn -> assert {:ok, [_, _, _]} = EventStartCheck.run() end)

    assert log =~ "[error]"
    assert log =~ "organization #{ctx.tenant}: a.differs, b.differs"
    # The same content under another definition, which the platform's next version replaces.
    assert log =~ "organization #{other}: c.same"
    # First, so a long list of organizations cannot cut it off.
    assert log =~ "[error] See docs/runbooks/event-start-versions.md: events start"
    assert File.exists?("docs/runbooks/event-start-versions.md")
  end

  test "a Binding nobody is recorded as choosing is a warning, and a later version no fault",
       ctx do
    publish!("held", ctx.tenant)
    subscribe!(ctx.tenant, "held")
    assert {:ok, [_written]} = EventStarts.apply()
    assert quiet?()

    publish!("held", ctx.platform, "Theirs")
    publish!("held", ctx.tenant, "Newer")

    log =
      capture_log([level: :warning], fn ->
        assert {:ok, [%{class: :binding_differs}]} = EventStartCheck.run()
      end)

    assert log =~ "[warning] See docs/runbooks/event-start-versions.md: events start the version"
    assert log =~ "no fault where the newest was published since"
    assert log =~ "organization #{ctx.tenant}: held"
    refute log =~ "[error]"
  end

  test "it is quiet for what a person or a release chose", ctx do
    Runs.pause_queues!()
    clinic = Runs.clinic!()

    person = publish!("person", ctx.platform)
    publish!("release", ctx.platform)
    Releases.release!(clinic, "check.release", [%{kind: "process", key: "release"}])

    Binding.bind!(
      %{
        kind: :process,
        key: "person",
        source: :platform,
        target_id: person.id,
        bound_version: 1,
        bound_by_id: clinic.admin.user.id
      },
      opts(clinic.tenant)
    )

    for key <- ["person", "release"] do
      publish!(key, clinic.tenant, "Ours")
      subscribe!(clinic.tenant, key)
    end

    assert quiet?()
  end

  test "it is quiet for a baseline followed, an own copy alone, and a key nobody published",
       ctx do
    publish!("baseline", ctx.platform)
    publish!("only.ours", ctx.tenant)
    for key <- ["baseline", "only.ours", "nowhere"], do: subscribe!(ctx.tenant, key)

    assert quiet?()
  end

  test "a comparison that cannot run is a warning, and nothing is raised" do
    for fail <- [
          fn -> AshEnterprise.Repo.query!("SELECT 1 FROM a_table_not_migrated_yet") end,
          fn -> exit(:timeout) end
        ] do
      # A failed statement ends its transaction, so it has one of its own here.
      log =
        capture_log([level: :warning], fn ->
          assert EventStartCheck.run(fn -> AshEnterprise.Repo.transaction(fail) end) == :error
        end)

      assert log =~ "[warning]"
      assert log =~ "could not compare the process versions events start"
      refute log =~ "[error]"
    end
  end

  test "at boot it is a task of its own that is not started again" do
    assert %{restart: :temporary, start: {Task, :start_link, [run]}} =
             EventStartCheck.child_spec([])

    assert is_function(run, 0)
  end

  test "the application starts it, unless it is turned off" do
    refute EventStartCheck in AshEnterprise.Application.children()

    Env.put_env(:ash_enterprise, :event_start_check?, true)
    assert EventStartCheck in AshEnterprise.Application.children()
  end

  defp quiet? do
    capture_log([level: :warning], fn -> assert EventStartCheck.run() == {:ok, []} end) == ""
  end

  defp opts(tenant), do: [actor: SystemActor.process(), tenant: tenant]
  defp unique, do: System.unique_integer([:positive])

  defp organization! do
    Seeder.seed_tenant(
      unique_name: "check-#{unique()}",
      email: "check-#{unique()}@example.com"
    ).organization.id
  end

  defp publish!(key, tenant, name \\ "Plain") do
    %{key: key, name: key, xml: xml(name)}
    |> Definition.create!(opts(tenant))
    |> Definition.publish!(opts(tenant))
  end

  defp subscribe!(tenant, process_key) do
    %{
      key: "check.#{unique()}",
      match_resource: "AshEnterprise.Credentialing.Credential",
      match_action: :record,
      match_action_type: :create,
      process_key: process_key
    }
    |> Subscription.create!(opts(tenant))
    |> Subscription.publish!(opts(tenant))
  end

  defp xml(name) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL"
                       xmlns:ash="https://github.com/lukegalea/ash_bpmn/ns">
      <bpmn2:process id="P" name="#{name}" isExecutable="true">
        <bpmn2:startEvent id="S"><bpmn2:outgoing>F</bpmn2:outgoing></bpmn2:startEvent>
        <bpmn2:endEvent id="E"><bpmn2:incoming>F</bpmn2:incoming></bpmn2:endEvent>
        <bpmn2:sequenceFlow id="F" sourceRef="S" targetRef="E"/>
      </bpmn2:process>
    </bpmn2:definitions>
    """
  end
end
