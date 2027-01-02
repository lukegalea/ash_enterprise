defmodule Mix.Tasks.AshEnterprise.Bpmn.Setup do
  @shortdoc "Publish baselines, create subscriptions, and leave running processes behind"

  @moduledoc """
  Makes the process surfaces show something real.

  Publishes the baselines, creates the access-request subscription in each seeded tenant, and
  then **drives four requests down all three branches of the gateway** so that every screen
  has something on it, and no branch of the published diagram is left unexercised:

    1. `low` — granted with no human involved, proof the engine runs end to end
    2. `high`, from an elevated request with a thin justification — an executive approval
    3. `high`, from a privileged request — the same branch by a different rule
    4. `medium` — a manager approval, so the task list has a row and `ManagerApproval` runs

  A seeded tenant follows the platform's baseline of the access-request process: an event
  starts what `AshEnterprise.Process.Resolver` answers, so the tenant needs no copy of its own
  and no `Binding`. One that an earlier run of this task gave a copy keeps it if it is bound to
  it, and follows the baseline if it is not.

  The fourth request is the one to be careful with when editing: the subscription's guard is
  `string length(data.justification) > 30` and the risk table's boundary is `< 40`, so only a
  standard-tier justification of 31 to 39 characters reaches `medium` at all. Three requests
  route to `low`, `high` and `high`, which is why `ManagerApproval` had never once executed
  before it was added.

  ## Why it drains the queue

  Oban runs asynchronously in dev, so a seed that submits four requests and exits leaves four
  processes sitting on their start nodes. Every screenshot would then show an idle system that
  technically works, which is the difference between a demo and a picture of one. This drains
  between steps, and waits for the jobs the application's own queues took first, which would
  otherwise be cut off when the task ends.

  ## Who asks, and running it again

  Each tenant's requests are submitted by one of its own people, the first who may submit one,
  with the authority they hold in that tenant.

  A second run changes nothing: a baseline whose document did not change gets no new version,
  and a request already there is not submitted again. A run that stopped half way is finished by
  the next one, which submits the requests that are missing and starts the ones no process
  answered yet. A tenant that has only requests of its own is left alone.

      mix ash_enterprise.bpmn.setup
  """

  use Mix.Task

  require Ash.Query
  require Ecto.Query

  alias AshEnterprise.Accounts.{BusinessUnit, User}
  alias AshEnterprise.Bpmn.{Instance, Subscription}
  alias AshEnterprise.Mix.Helpers
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.Process.Resolver
  alias AshEnterprise.Repo
  alias AshEnterprise.Security.{AccessRequest, ActorContext, Role}

  @impl Mix.Task
  def run(argv) do
    Helpers.parse_opts!(__MODULE__, argv, [])

    Mix.Task.run("app.start")
    Mix.Task.rerun("ash_enterprise.bpmn.publish")

    for organization <- tenants() do
      seed_tenant_demo(organization)
    end

    Mix.shell().info("\nDone. Visit /app/tasks, /app/processes and /app/triggers.")
  end

  defp seed_tenant_demo(organization) do
    Mix.shell().info("\n#{organization.unique_name}:")

    # The catalogue itself is derived from the resources that exist, so a resource added after
    # the last seed has no privileges at all -- not merely ungranted ones. Idempotent.
    Seeder.seed_privileges()

    # New resources mean new privileges, and the Administrator role was granted its set at
    # provisioning time. Without this the seeded admin cannot submit a request on a resource
    # that did not exist when their role was built -- a forbidden write that reads as a bug in
    # the resource rather than as a stale grant.
    case Seeder.regrant_administrator_privileges(organization.id) do
      0 -> :ok
      n -> Mix.shell().info("  granted #{n} new privilege(s) to Administrator")
    end

    ensure_subscription(organization.id)
    role = ensure_role(organization.id)

    seed_requests(organization.id, role)
  end

  # Every seeded tenant except the platform organization, which owns baselines and is not a
  # customer -- it has no users and nothing should run in it.
  defp tenants do
    platform = Resolver.platform_tenant()

    AshEnterprise.Accounts.Organization
    |> Ash.Query.for_read(:read)
    |> Ash.read!(actor: SystemActor.seed(), authorize?: false)
    |> Enum.reject(&(&1.id == platform))
  end

  # The one recipe that runs as the person who caused it: the writer of an access request
  # is the person asking (`AshEnterprise.Bpmn.Subscription.Authority`). Set explicitly,
  # because a draft defaults to human tasks only and this process grants a role.
  #
  # A row published before subscriptions carried an authority reads as human tasks only,
  # so its process would stop at its first service task. It is retired and replaced by a
  # new version that says who it runs as.
  defp ensure_subscription(tenant) do
    opts = [actor: SystemActor.process(), tenant: tenant]

    published =
      Subscription
      |> Ash.Query.for_read(:read)
      |> Ash.Query.filter(key == "access_request.submitted" and status == :published)
      |> Ash.read!(opts)

    if published != [] and Enum.all?(published, &(&1.authority == :causing_person)) do
      Mix.shell().info("  subscription access_request.submitted already published")
    else
      Enum.each(published, &Subscription.retire!(&1, opts))

      # Not in one transaction: publishing rebuilds the trigger index once it has committed,
      # and inside an outer one the index would be read before the row is there and miss it.
      opts
      |> subscription_draft()
      |> Subscription.set_authority!(:causing_person, opts)
      |> Subscription.publish!(opts)

      Mix.shell().info(
        "  subscription access_request.submitted published, running as the causing person"
      )
    end
  end

  @subscription %{
    key: "access_request.submitted",
    match_resource: "AshEnterprise.Security.AccessRequest",
    match_action: :submit,
    match_action_type: :create,
    guard_feel: "string length(data.justification) > 30",
    process_key: "access_request.grant"
  }

  # The draft a run that stopped before publishing left, if it is this recipe's. Another draft
  # of the key is somebody's work in progress: creating beside it is refused, and says so.
  defp subscription_draft(opts) do
    draft =
      Subscription
      |> Ash.Query.filter(key == ^@subscription.key and status == :draft)
      |> Ash.read_one!(opts)

    if draft && Map.take(draft, Map.keys(@subscription)) == @subscription,
      do: draft,
      else: Subscription.create!(@subscription, opts)
  end

  # The role the seeded access requests request: found or created through the
  # seeder like the starter roles (`AshEnterprise.Platform.Seeder.ensure_role/3`),
  # carrying no grants of its own — the process grants the role to the person
  # the request reads for.
  @report_reader_recipe %{
    key: :report_reader,
    name: "Report Reader",
    description: "Granted by the access-request process to the person the request reads for.",
    grants: []
  }

  defp ensure_role(tenant) do
    Seeder.ensure_role(tenant, @report_reader_recipe, dry_run?: false)

    Role
    |> Ash.Query.filter(name == "Report Reader")
    |> Ash.read_one!(actor: SystemActor.seed(), tenant: tenant)
  end

  # A person of this tenant who may submit a request there, carrying the context built for it.
  # Their grants in another tenant mean nothing here, so nobody else will do.
  defp requester(tenant) do
    User
    |> Ash.Query.filter(
      lifecycle_status == :active and
        exists(
          BusinessUnit,
          id == parent(owning_business_unit_id) and is_nil(archived_at) and
            organization_id == ^tenant
        )
    )
    |> Ash.Query.sort(created_on: :asc, id: :asc)
    |> Ash.read!(actor: SystemActor.seed())
    |> Enum.find_value(fn user ->
      person = ActorContext.attach(user, ActorContext.build(user, tenant: tenant))
      if Ash.can?({AccessRequest, :submit}, person, tenant: tenant), do: person
    end)
  end

  # The fourth is the `medium` request, and the reason it is written to a length rather than to
  # read nicely. The trigger's guard is `string length(data.justification) > 30` and the risk
  # table's boundary is `< 40`, so a request only reaches `medium` -- and therefore only
  # reaches `ManagerApproval` -- with a standard-tier justification between 31 and 39
  # characters. This one is 37.
  #
  # Without it the whole middle branch of the diagram was unreachable from the seed: the
  # other three route to `low`, `high` and `high`, so both approval tasks were executive
  # ones and `ManagerApproval` had never executed. A demo that leaves a branch of its own
  # diagram unexercised is the kind of thing a screenshot hides rather than reveals.
  @requests [
    {:standard, "Quarterly compliance reporting for the EMEA region, as the auditors asked."},
    {:elevated, "Elevated for the migration window."},
    {:privileged, "Privileged access for the incident review, scoped to the affected unit only."},
    {:standard, "Standing report access for month-end."}
  ]

  # The cursor was established when the subscription was published -- the publish lane is
  # the host's job, and `AshEnterprise.Bpmn.Subscription` performs it -- so everything
  # submitted from here on sits ahead of it. A cursor created *after* these writes would
  # start at the newer high-water mark and dispatch none of them.
  defp seed_requests(tenant, role) do
    present = tenant |> requests() |> Enum.map(& &1.justification)
    {seeded, missing} = Enum.split_with(@requests, fn {_tier, text} -> text in present end)

    cond do
      present != [] and seeded == [] ->
        Mix.shell().info("  this tenant has access requests of its own; none added")

      missing != [] ->
        submit_as(requester(tenant), missing, role, tenant)

      unanswered(tenant) != [] ->
        start(tenant, "requests already seeded; starting the ones no process had answered")

      true ->
        Mix.shell().info("  requests already seeded")
    end
  end

  defp submit_as(nil, _missing, _role, _tenant) do
    Mix.shell().info("  (nobody in this tenant may submit an access request; skipping requests)")
  end

  defp submit_as(person, missing, role, tenant) do
    Enum.each(missing, fn {tier, text} -> submit(tenant, role, person, tier, text) end)
    start(tenant, "#{length(missing)} request(s) submitted")
  end

  defp start(tenant, done) do
    drain(tenant)
    Mix.shell().info("  " <> done)

    case unanswered(tenant) do
      [] ->
        Mix.shell().info("  each seeded request has its process")

      left ->
        Mix.shell().error("  #{length(left)} seeded request(s) started no process")
    end
  end

  defp requests(tenant) do
    AccessRequest
    |> Ash.Query.for_read(:read)
    |> Ash.read!(actor: SystemActor.process(), tenant: tenant)
  end

  # The seeded requests with no process: a run stopped before they were swept.
  defp unanswered(tenant) do
    texts = Enum.map(@requests, fn {_tier, text} -> text end)
    ids = for request <- requests(tenant), request.justification in texts, do: request.id

    answered =
      Instance
      |> Ash.Query.filter(subject_id in ^ids)
      |> Ash.Query.select([:subject_id])
      |> Ash.read!(actor: SystemActor.process(), tenant: tenant)
      |> Enum.map(& &1.subject_id)

    ids -- answered
  end

  defp submit(tenant, role, user, tier, justification) do
    # Ash.read_one! types its result as `any()`, so `role.id` is `term()` while
    # the submit contract wants a uuid string. Narrow at the boundary so a bad
    # id fails loudly here, not as a cast error deep inside the action.
    requested_role_id = assert_role_id!(role.id, tenant)

    # `requested_role_id` is a belongs_to FK input: accepted by the action but
    # not a public attribute. The keyword form keeps all three inputs in one
    # place; Ash.CodeInterface converts it to the same input map at runtime.
    AccessRequest.submit!(
      [
        justification: justification,
        requested_role_tier: tier,
        requested_role_id: requested_role_id
      ],
      actor: user,
      tenant: tenant
    )
  end

  defp assert_role_id!(id, _tenant) when is_binary(id), do: id

  defp assert_role_id!(id, tenant),
    do:
      raise(
        "expected role id to be a binary uuid, got: #{inspect(id)} (tenant #{inspect(tenant)})"
      )

  # Both queues, not just `:bpmn`. Jobs enqueued before the queue fix landed sit on
  # `:default`, and a seed that drained only one left processes parked on their start nodes
  # -- a demo of a system that has done nothing, which is the failure this whole task exists
  # to avoid.
  @queues [:bpmn, :default]
  @settle_ms 30_000

  # See the moduledoc. Without this every process sits on its start node and every screen
  # shows a system that has done nothing.
  defp drain(tenant) do
    started = DateTime.utc_now()
    AshBpmn.Triggers.SweepWorker.perform(%Oban.Job{args: %{"tenant" => tenant}})
    settle(started, System.monotonic_time(:millisecond) + @settle_ms)
  end

  # The application's own queues run while this does, and take some of the jobs. Ending the
  # task would cut those off, so it waits for them, and drains what they enqueued.
  defp settle(started, deadline) do
    for queue <- @queues, do: Oban.drain_queue(queue: queue, with_recursion: true)

    cond do
      not busy?(started) ->
        :ok

      System.monotonic_time(:millisecond) < deadline ->
        Process.sleep(100)
        settle(started, deadline)

      true ->
        Mix.shell().error("  some jobs are still running; the application finishes them")
    end
  end

  # A job an earlier run left `executing` is not this run's to wait for.
  defp busy?(started) do
    Oban.Job
    |> Ecto.Query.where([job], job.queue in ^Enum.map(@queues, &to_string/1))
    |> Ecto.Query.where(
      [job],
      job.state == "available" or (job.state == "executing" and job.attempted_at >= ^started)
    )
    |> Repo.exists?(prefix: Oban.config().prefix)
  end
end
