defmodule AshEnterprise.Showcase.LicenceReaderTest do
  @moduledoc """
  Showcase slice 2 below the tour: the licence reader
  (`AshEnterprise.Credentialing.LicenceReader`) on the seeded clinic, in recorded mode
  (`AshEnterprise.Showcase.RecordedModel`), with no model and no key.

  A reading records typed findings citing the document lines they rest on; a model that
  times out mid-run resumes from the recorded lookups without looking again (F1); a
  long bundle runs out of budget with a typed reason (F8); erasing the clinician erases
  the run's journal and tool-call arguments while the rows and the audit chain stay
  (F11).

  Jobs are drained by hand: `:agent_runs` takes the steps, `:execution` the tool calls.
  """

  use AshEnterprise.DataCase, async: false

  # The clinic's demo data ingests its licence documents into the evidence store.
  @moduletag evidence: true
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0]
  import Ecto.Query, only: [from: 2]

  alias AshEnterprise.AI.Models
  alias AshEnterprise.Credentialing.DemoData
  alias AshEnterprise.Credentialing.Findings
  alias AshEnterprise.Erasure.Shredded
  alias AshEnterprise.Execution
  alias AshEnterprise.Faults
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Showcase.Credentialing, as: Tour
  alias AshEnterprise.Showcase.RecordedModel

  setup do
    admin = tenant!()
    %{admin: admin, tenant: admin.tenant, clinic: DemoData.populate(admin.tenant)}
  end

  defp actor(user, tenant),
    do: ActorContext.attach(user, ActorContext.build(user, tenant: tenant))

  defp credential(clinic, number), do: Enum.find(clinic.credentials, &(&1.number == number))

  # Takes steps and runs tool calls as their jobs do, until nothing is left to drain.
  defp drive!(run, tenant) do
    drain!()
    Execution.get_agent_run!(run.id, authorize?: false, tenant: tenant)
  end

  # What the run's `:step` jobs and its tool calls' `:execute` jobs do, until neither
  # queue has anything left.
  defp drain!(rounds \\ 12)
  defp drain!(0), do: :ok

  defp drain!(rounds) do
    steps = Oban.drain_queue(queue: :agent_runs, with_recursion: true)
    calls = Oban.drain_queue(queue: :execution, with_recursion: true)

    if steps.success + steps.failure + calls.success + calls.failure > 0,
      do: drain!(rounds - 1),
      else: :ok
  end

  defp reading(run, viewer) do
    viewer |> Tour.readings() |> Enum.find(&(&1.run.id == run.id))
  end

  test "the recorded model is in-zone and replays a case's turns from its transcript" do
    target = Models.resolve(Models.recorded_spec("credentialing.licence_reader"))
    assert {target.profile, target.residency} == {"recorded", :in_zone}

    assert RecordedModel.recorded?("credentialing.licence_reader")
    refute RecordedModel.recorded?("../credentialing.licence_reader")
    assert "DEMO-PT-0001" in RecordedModel.cases("credentialing.licence_reader")
  end

  test "a reading records typed findings that cite the lines they rest on", %{
    clinic: clinic,
    tenant: tenant
  } do
    rosa = actor(clinic.coordinator, tenant)
    credential = credential(clinic, "DEMO-PT-0001")

    assert {:ok, run} = Tour.start_reading(credential.id, rosa)
    done = drive!(run, tenant)
    assert done.status == :completed

    reading = reading(run, rosa)
    assert Enum.all?(reading.model_calls, &(&1.outcome == :ok))

    found = Map.new(reading.findings, &{&1.question, &1})
    assert found["licence_number"].value == "DEMO-PT-0001"
    assert found["licence_number"].status == "found"
    assert [%{line: 5, text: "Licence number: DEMO-PT-0001"}] = found["licence_number"].lines
    assert found["licence_valid_until"].value == "2028-06-30"
    assert [%{line: 6}] = found["licence_valid_until"].lines

    judgment = found["licence_number"].judgment
    assert judgment.run_id == to_string(run.id)
    assert judgment.invocation_id
    assert judgment.step_id
    assert judgment.tool_call_id
    assert judgment.model_spec_requested == "recorded:credentialing.licence_reader"

    # On the case: the credential's detail says what was found and where.
    [loaded] =
      AshEnterprise.Credentialing.list_credentials!(
        actor: rosa,
        tenant: tenant,
        query: [filter: [id: credential.id]],
        load: [:document_findings]
      )

    assert loaded.document_findings =~ "Licence number: DEMO-PT-0001"
    assert loaded.document_findings =~ "line 5"
  end

  test "a reader without the licence number's column grant does not read it in what was found",
       %{clinic: clinic, tenant: tenant} do
    rosa = actor(clinic.coordinator, tenant)
    # A committee member reads every record of the clinic, and not the number column.
    kenji = actor(hd(clinic.committee), tenant)
    credential = credential(clinic, "DEMO-PT-0001")

    assert {:ok, run} = Tour.start_reading(credential.id, rosa)
    assert drive!(run, tenant).status == :completed

    seen = loaded_with_findings(credential, kenji, tenant)
    assert %Ash.ForbiddenField{} = seen.number
    refute seen.document_findings =~ "DEMO-PT-0001"
    assert seen.document_findings =~ "Licence number: hidden"
    # What the column does not cover is still there: the date the licence is valid until.
    assert seen.document_findings =~ "Valid until: 2028-06-30"

    documents =
      AshEnterprise.Credentialing.list_licence_documents!(
        actor: kenji,
        tenant: tenant,
        query: [filter: [credential_id: credential.id]]
      )

    # The documents' own titles do not copy the number.
    assert documents != []
    refute Enum.any?(documents, &(&1.title =~ "DEMO-PT-0001"))

    # The findings themselves, as any page reads them: the value and the line it cites
    # are masked, and the rest stays.
    found =
      documents
      |> Findings.for_documents(actor: kenji, tenant: tenant)
      |> Enum.uniq_by(& &1.question)
      |> Map.new(&{&1.question, &1})

    assert %Ash.ForbiddenField{} = found["licence_number"].value
    assert found["licence_number"].status == "found"
    assert [%{line: 5, text: %Ash.ForbiddenField{}}] = found["licence_number"].lines
    assert found["licence_valid_until"].value == "2028-06-30"

    # The coordinator holds the column, and reads it in the findings too.
    assert loaded_with_findings(credential, rosa, tenant).document_findings =~
             "Licence number: DEMO-PT-0001"
  end

  test "a finding's lineage is what AshAgent.Lineage reads from its own invocation", %{
    clinic: clinic,
    tenant: tenant
  } do
    rosa = actor(clinic.coordinator, tenant)
    credential = credential(clinic, "DEMO-PT-0001")

    assert {:ok, run} = Tour.start_reading(credential.id, rosa)
    assert drive!(run, tenant).status == :completed

    judgments = reading(run, rosa).findings |> Enum.map(& &1.judgment)
    assert judgments != []

    for judgment <- judgments do
      invocation =
        Execution.get_invocation!(judgment.invocation_id, authorize?: false, tenant: tenant)

      # The context the executor hands the target, read the way the action reads it.
      expected =
        AshAgent.Lineage.from_context(%{
          ash_agent: AshAgent.Invocation.Executor.context(invocation)
        })

      assert expected == %{
               run_id: to_string(run.id),
               step_id: to_string(invocation.step_seq),
               tool_call_id: invocation.tool_call_id,
               invocation_id: invocation.id
             }

      assert %{
               run_id: judgment.run_id,
               step_id: judgment.step_id,
               tool_call_id: judgment.tool_call_id,
               invocation_id: judgment.invocation_id
             } == expected
    end
  end

  describe "a finding recorded outside a well-formed invocation" do
    @no_lineage %{run_id: nil, step_id: nil, tool_call_id: nil, invocation_id: nil}

    setup %{clinic: clinic, tenant: tenant} do
      %{rosa: actor(clinic.coordinator, tenant)}
    end

    test "no agent context records no lineage", %{rosa: rosa, tenant: tenant} do
      assert record_with!(%{}, rosa, tenant) == @no_lineage
      assert record_with!(%{ash_agent: nil}, rosa, tenant) == @no_lineage
      assert record_with!(%{ash_agent: %{}}, rosa, tenant) == @no_lineage
    end

    test "a malformed context records no lineage, and records the finding", %{
      rosa: rosa,
      tenant: tenant
    } do
      for ash_agent <- [
            %{invocation_id: %{}},
            %{run_id: :not_an_id},
            %{run_id: ["r1"]},
            "run:r1:1:call_1",
            [invocation_id: "inv-1"]
          ] do
        assert record_with!(%{ash_agent: ash_agent}, rosa, tenant) == @no_lineage
      end
    end

    test "a key that only looks like a run's names no run when the invocation has none", %{
      rosa: rosa,
      tenant: tenant
    } do
      foreign = %{
        invocation_id: "inv-foreign",
        invocation_key: "run:someone-elses-run:3:call_9",
        run_id: nil,
        step_seq: nil,
        tool_call_id: nil
      }

      assert record_with!(%{ash_agent: foreign}, rosa, tenant) ==
               %{@no_lineage | invocation_id: "inv-foreign"}
    end

    test "an invocation is attributed to the run stored with it, not the one its key names",
         %{rosa: rosa, tenant: tenant} do
      invocation = %{
        invocation_id: "inv-1",
        invocation_key: "run:key-run:9:call_key",
        run_id: "stored-run",
        step_seq: 2,
        tool_call_id: "call_stored"
      }

      assert record_with!(%{ash_agent: invocation}, rosa, tenant) == %{
               run_id: "stored-run",
               step_id: "2",
               tool_call_id: "call_stored",
               invocation_id: "inv-1"
             }
    end

    defp record_with!(context, rosa, tenant) do
      args = %{
        number: "DEMO-PT-0001",
        kind: :certificate,
        question: :licence_number,
        status: :found,
        value: "DEMO-PT-0001",
        lines: [5]
      }

      %{"judgment" => id} =
        AshEnterprise.Credentialing.LicenceDocument
        |> Ash.ActionInput.for_action(:record_finding, args,
          actor: rosa,
          tenant: tenant,
          context: context
        )
        |> Ash.run_action!()

      AshEnterprise.SystemOne.Judgment
      |> Ash.get!(id, actor: rosa, tenant: tenant)
      |> Map.take([:run_id, :step_id, :tool_call_id, :invocation_id])
    end
  end

  defp loaded_with_findings(credential, viewer, tenant) do
    [loaded] =
      AshEnterprise.Credentialing.list_credentials!(
        actor: viewer,
        tenant: tenant,
        query: [filter: [id: credential.id]],
        load: [:document_findings]
      )

    loaded
  end

  test "F1: the model times out after the lookups; the run resumes and looks nothing up again",
       %{clinic: clinic, tenant: tenant} do
    rosa = actor(clinic.coordinator, tenant)
    credential = credential(clinic, "DEMO-RN-0002")

    :ok = Tour.time_out_model_after_lookups()
    on_exit(fn -> Faults.disarm(Tour.timeout_point()) end)

    {:ok, run} = Tour.start_reading(credential.id, rosa)
    interrupted = drive!(run, tenant)
    assert interrupted.status == :running

    reading = reading(run, rosa)
    assert [%{outcome: :ok}, %{outcome: :error}] = reading.model_calls
    assert [_, _] = reading.lookups
    assert Enum.all?(reading.lookups, &(&1.status == :succeeded and &1.attempt_count == 1))

    # The lease runs out; the recover sweep queues the run again.
    past = DateTime.add(DateTime.utc_now(), -60, :second)

    {1, _} =
      AshEnterprise.Repo.update_all(
        from(r in "exec_agent_runs", where: r.id == type(^run.id, Ecto.UUID)),
        set: [lease_expires_at: past]
      )

    {:ok, _} =
      Execution.recover_agent_run(interrupted, actor: SystemActor.oban(), tenant: tenant)

    done = drive!(run, tenant)
    assert done.status == :completed

    reading = reading(run, rosa)
    assert [:ok, :error, :ok, :ok] == Enum.map(reading.model_calls, & &1.outcome)
    assert Enum.all?(reading.lookups, &(&1.attempt_count == 1))
    assert length(reading.lookups) == 2
    assert length(reading.findings) == 2
  end

  test "F8: a long bundle runs out of budget, says why, and goes on once extended",
       %{clinic: clinic, tenant: tenant} do
    rosa = actor(clinic.coordinator, tenant)
    director = actor(clinic.director, tenant)
    credential = credential(clinic, "DEMO-OT-0003")

    {:ok, run} = Tour.start_reading(credential.id, rosa)
    waiting = drive!(run, tenant)

    assert {waiting.status, waiting.blocked_on, waiting.error_code} ==
             {:waiting, :budget, "token_budget"}

    assert {:error, %Ash.Error.Forbidden{}} = Tour.extend_budget(run.id, 4_000, rosa)
    assert {:ok, _} = Tour.extend_budget(run.id, 4_000, director)

    done = drive!(run, tenant)
    assert done.status == :completed

    found = Map.new(reading(run, rosa).findings, &{&1.question, &1})
    assert found["licence_valid_until"].status == "ambiguous"
    assert found["licence_valid_until"].value == nil
    assert [%{line: 6}, %{line: 7}] = found["licence_valid_until"].lines
  end

  test "F11: erasing the clinician erases the run's journal and tool-call arguments; the rows and the audit chain stay",
       %{admin: admin, clinic: clinic, tenant: tenant} do
    rosa = actor(clinic.coordinator, tenant)
    credential = credential(clinic, "DEMO-SLT-0004")

    {:ok, run} = Tour.start_reading(credential.id, rosa)
    assert drive!(run, tenant).status == :completed

    before = reading(run, rosa)
    assert Enum.all?(before.steps, & &1.recorded?)
    refute before.erased?

    assert {:error, %Ash.Error.Forbidden{}} = Tour.erase_clinician(credential.id, rosa)

    Seeder.grant_platform_operator(admin.user)
    operator = actor(admin.user, tenant)
    assert {:ok, %{status: :shredded}} = Tour.erase_clinician(credential.id, operator)

    after_erasure = reading(run, operator)
    assert after_erasure.erased?
    assert length(after_erasure.steps) == length(before.steps)
    refute Enum.any?(after_erasure.steps, & &1.recorded?)
    assert after_erasure.calls != []
    assert Enum.all?(after_erasure.calls, &Shredded.shredded?(&1.args))

    assert Tour.chain_verifies?(tenant)
  end
end
