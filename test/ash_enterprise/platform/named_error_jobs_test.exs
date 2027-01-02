defmodule AshEnterprise.Platform.NamedErrorJobsTest do
  @moduledoc """
  On a host that encrypts these fields, an error is named by its type: in the jobs of the
  triggers outside `ash_agent`'s resources, in the log and in the spans. The person who calls
  the same action gets it in full.
  """

  # async: false: it reads the node's spans and swaps application env.
  use AshEnterprise.DataCase, async: false
  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Test.RefusedWrite

  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Credentialing.RegistryApi.Transport
  alias AshEnterprise.Integration
  alias AshEnterprise.Integration.Operations.Delivery, as: ProviderDelivery
  alias AshEnterprise.Integration.Outbound.Delivery, as: OutboundDelivery
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Quality
  alias AshEnterprise.Repo
  alias AshEnterprise.SystemOne.JudgedFields
  alias AshEnterprise.Test.{DailyFixtures, OutboundWebhooks}
  alias AshEnterprise.Test.Execution.{Authority, NoNetwork, Runs}
  alias AshEnterprise.Test.Quality.{ReferralReplier, SuiteRuns}

  # The trigger's job, run as Oban runs it.
  defp assert_job_named(record, trigger, queue, worker) do
    Repo.delete_all(Oban.Job)
    AshOban.run_trigger(record, trigger)

    {drained, log, spans} =
      watch(fn -> Oban.drain_queue(queue: queue, with_scheduled: true) end)

    assert %{failure: 1} = drained
    assert_named([job_errors!(worker), log, spans])
  end

  defp assert_full(fun) do
    {{:raised, error}, _log, spans} = watch(fun)
    assert Exception.message(error) =~ content()
    assert_named([spans])
  end

  test "a suite run's finish" do
    Runs.in_zone!()
    Runs.pause_queues!()
    :ok = NoNetwork.block!()
    clinic = Runs.clinic!()
    Authority.start_grant!(clinic.admin, clinic.admin, SuiteRuns.agent())
    Runs.published!(clinic, %{}, ReferralReplier)
    run = SuiteRuns.started!(clinic, SuiteRuns.suite!(clinic, "clinic.named", ["one"]))
    run = Quality.get_suite_run!(run.id, Runs.oban(clinic.tenant))

    refuse!("quality_case_results", "INSERT")
    assert_job_named(run, :finish, :quality, Quality.SuiteRun.FinishWorker)
    assert_full(fn -> Ash.update!(run, %{}, [action: :finish] ++ Runs.oban(clinic.tenant)) end)
  end

  test "a provider delivery's follow-up" do
    delivery =
      Integration.receive_provider_delivery!(
        %{provider: "credential-registry", dedup_key: "d-#{unique()}", subject_id: "act-0"},
        actor: SystemActor.oban()
      )

    restore_env_after(Transport)
    AshEnterprise.Test.RegistryActivation.point_transport!()

    Req.Test.stub(Transport, fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, ~s({"id": "act-0"}))
    end)

    refuse!("integration_provider_webhook_deliveries", "UPDATE")
    assert_job_named(delivery, :follow_up, :ingestion, ProviderDelivery.FollowUpWorker)

    assert_full(fn ->
      Ash.update!(delivery, %{}, action: :mark_followed_up, actor: SystemActor.oban())
    end)
  end

  test "an outbound delivery" do
    OutboundWebhooks.stub_network!()
    OutboundWebhooks.receiver!()
    admin = DailyFixtures.tenant!()
    endpoint = OutboundWebhooks.endpoint!(admin)
    OutboundWebhooks.team!(admin, "Synthetic team")
    OutboundWebhooks.fan_out!(endpoint)
    [delivery] = OutboundWebhooks.deliveries(endpoint)

    refuse!("integration_outbound_deliveries", "UPDATE")
    assert_job_named(delivery, :deliver, :webhooks, OutboundDelivery.DeliverWorker)
    assert_full(fn -> OutboundWebhooks.deliver!(delivery) end)
  end

  test "a task's reassessment" do
    restore_env_after(JudgedFields)
    Application.put_env(:ash_enterprise, JudgedFields, assessor: {__MODULE__, :assess, []})
    ctx = DailyFixtures.tenant!()
    task = task!(ctx, "SYNTHETIC book the venue")
    admit!(task)
    task = task!(ctx, "SYNTHETIC book the larger venue", task.external_id)

    assert_job_named(
      task,
      :reassess_judgments,
      :system_one,
      Task.ReassessJudgmentsWorker
    )
  end

  @doc false
  def assess(_request),
    do: Repo.query!("DO $$ BEGIN RAISE EXCEPTION '#{content()}'; END $$")

  defp task!(ctx, title, external_id \\ nil) do
    Task
    |> Ash.Changeset.for_create(
      :upsert_from_source,
      %{
        title: title,
        status: :open,
        source: "slack",
        external_system: "slack",
        external_id: external_id || "SYNTHETIC-#{unique()}",
        owner_id: ctx.user.id,
        owner_type: :user,
        owning_user_id: ctx.user.id,
        owning_business_unit_id: ctx.user.owning_business_unit_id
      },
      tenant: ctx.tenant,
      authorize?: false
    )
    |> Ash.create!()
  end

  # A fact the retitling turns stale, so the job has something to assess.
  defp admit!(task) do
    [field] = JudgedFields.fields(Task)

    {:ok, :materialised} =
      AshJudgments.Facts.Materialiser.materialise(%{
        result: :admitted,
        subject: JudgedFields.subject(Task, task.id),
        predicate: field.question_id,
        value: true,
        holds: true,
        grade: :grant,
        scope: nil,
        subject_state_digest: task.judgment_digests[field.question_id],
        valid_until: nil,
        effective_at: DateTime.add(DateTime.utc_now(), -60, :second),
        id: Ash.UUID.generate()
      })
  end

  defp restore_env_after(key) do
    previous = Application.fetch_env(:ash_enterprise, key)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:ash_enterprise, key, value)
        :error -> Application.delete_env(:ash_enterprise, key)
      end
    end)
  end

  defp unique, do: System.unique_integer([:positive])
end
