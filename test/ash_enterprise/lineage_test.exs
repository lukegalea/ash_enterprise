defmodule AshEnterprise.LineageTest do
  @moduledoc """
  The lineage store, end to end below the web: events coalesce into jobs,
  runs and job runs; whose run an event is comes from host metadata and
  never from the event; facets stay structural; the graph derives per
  window and job; nobody reads another tenant's lineage; retention deletes.
  """

  use AshEnterprise.DataCase, async: true

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3, person!: 3]
  import AshEnterprise.Test.LineageFixtures

  alias AshEnterprise.Lineage.{
    Diagram,
    Focus,
    Graph,
    GraphSource,
    Job,
    JobRun,
    Links,
    Query,
    Recorder,
    Retention,
    Run,
    Store,
    Transport
  }

  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Surfaces

  require Ash.Query

  @sources %{"namespace" => "ingestion", "name" => "ingestion_source_objects"}
  @messages %{"namespace" => "canonical", "name" => "canonical_messages"}

  setup do
    inline_store!()
    %{admin: quietly(&tenant!/0)}
  end

  # A sync-shaped batch: the sync's START, `rows` landings with no tenant of
  # their own, a projection, and the sync's end.
  defp sync_batch(tenant, opts \\ []) do
    correlation = Keyword.get(opts, :correlation, Ash.UUID.generate())
    at = Keyword.get(opts, :at, DateTime.utc_now())
    rows = Keyword.get(opts, :rows, 3)
    land_run = AshEnterprise.Lineage.job_run_id(correlation, "ingestion", "source_object.land")
    project_run = AshEnterprise.Lineage.job_run_id(correlation, "canonical", "projection.gmail")
    meta = %{tenant: tenant, linked_account_id: opts[:linked_account_id]}
    later = fn seconds -> DateTime.add(at, seconds, :second) end

    sync = fn type, extra ->
      event(
        type,
        "ingestion",
        "gmail.sync",
        [run_id: correlation, inputs: ["gmail.source"], outputs: [@sources]] ++ extra
      )
    end

    landings =
      for n <- 1..rows do
        {event(:complete, "ingestion", "source_object.land",
           run_id: land_run,
           correlation_id: correlation,
           outputs: [@sources],
           at: later.(n)
         ), %{tenant: nil}}
      end

    ending =
      case Keyword.get(opts, :outcome, :complete) do
        :complete -> {sync.(:complete, at: later.(rows + 2)), meta}
        :fail -> {sync.(:fail, at: later.(rows + 2), error: "unauthorized"), meta}
        :running -> nil
      end

    entries =
      [{sync.(:start, at: at), meta}] ++
        landings ++
        [
          {event(:start, "canonical", "projection.gmail",
             run_id: project_run,
             correlation_id: correlation,
             inputs: [@sources],
             outputs: [@messages],
             at: later.(rows + 1)
           ), meta},
          {event(:complete, "canonical", "projection.gmail",
             run_id: project_run,
             correlation_id: correlation,
             inputs: [@sources],
             outputs: [@messages],
             at: later.(rows + 1)
           ), meta}
        ] ++ List.wrap(ending)

    {correlation, entries}
  end

  defp read(resource, %{actor: actor, tenant: tenant}),
    do: resource |> Ash.Query.for_read(:read, %{}, actor: actor, tenant: tenant) |> Ash.read!()

  defp job_runs(run_id, admin) do
    JobRun
    |> Ash.Query.filter(lineage_run_id == ^run_id)
    |> Ash.read!(actor: admin.actor, tenant: admin.tenant)
    |> Map.new(&{JobRun.label(&1), &1})
  end

  describe "the store" do
    test "a sync's events are one run: its jobs coalesce, untenanted landings inherit its tenant",
         %{admin: admin} do
      {correlation, entries} = sync_batch(admin.tenant, rows: 50)
      assert %{events: 54, runs: 1, job_runs: 3, jobs: 3, dropped: 0} = Recorder.write(entries)

      run =
        Ash.get!(Run, correlation,
          actor: admin.actor,
          tenant: admin.tenant,
          load: [:state, :job_count, :event_count]
        )

      assert run.correlation_id == correlation
      assert run.job_label == "ingestion.gmail.sync"
      assert %{state: :complete, job_count: 3, event_count: 54} = run

      runs = job_runs(correlation, admin)
      land = runs["ingestion.source_object.land"]
      assert land.event_count == 50
      assert land.organization_id == admin.tenant
      assert land.outputs == [@sources]

      projection = runs["canonical.projection.gmail"]
      assert projection.inputs == [@sources]
      assert projection.outputs == [@messages]
      assert projection.state == :complete
    end

    test "writing a run's later events updates it rather than adding rows", %{admin: admin} do
      {correlation, entries} = sync_batch(admin.tenant, outcome: :running)
      Recorder.write(entries)

      assert %{state: :running} =
               Ash.get!(Run, correlation, actor: admin.actor, tenant: admin.tenant, load: :state)

      Recorder.write([
        {event(:fail, "ingestion", "gmail.sync", run_id: correlation, error: "unauthorized"),
         %{tenant: admin.tenant}}
      ])

      run =
        Ash.get!(Run, correlation,
          actor: admin.actor,
          tenant: admin.tenant,
          load: [:state, :error_message, :job_count]
        )

      assert %{state: :failed, error_message: "unauthorized", job_count: 3} = run

      sync = job_runs(correlation, admin)["ingestion.gmail.sync"]
      assert %{state: :failed, event_count: 2} = sync
      assert sync.ended_at

      [job] =
        Job
        |> Ash.Query.filter(name == "gmail.sync")
        |> Ash.read!(actor: admin.actor, tenant: admin.tenant)

      assert %{last_state: :failed, last_error: "unauthorized", run_count: 1} = job
    end

    test "another tenant's events inside a correlation are that tenant's own run", %{
      admin: admin
    } do
      other = quietly(&tenant!/0)
      {correlation, entries} = sync_batch(admin.tenant)

      foreign =
        {event(:complete, "canonical", "message.upsert",
           run_id: AshEnterprise.Lineage.job_run_id(correlation, "canonical", "message.upsert"),
           correlation_id: correlation,
           outputs: [@messages]
         ), %{tenant: other.tenant}}

      Recorder.write(entries ++ [foreign])

      assert [%Run{id: ^correlation}] = read(Run, admin)
      assert [%Run{id: theirs, correlation_id: ^correlation}] = read(Run, other)
      refute theirs == correlation
      assert ["canonical.message.upsert"] = read(JobRun, other) |> Enum.map(&JobRun.label/1)
      refute "canonical.message.upsert" in Enum.map(read(JobRun, admin), &JobRun.label/1)
    end

    test "a correlation no tenant touched belongs to the platform organization", %{admin: admin} do
      platform = Seeder.seed_platform_organization()
      correlation = Ash.UUID.generate()

      Recorder.write([
        {event(:complete, "security", "privilege.create", run_id: correlation), %{tenant: nil}}
      ])

      assert [] = read(Run, admin)

      assert %Run{organization_id: org} =
               Ash.get!(Run, correlation, authorize?: false, tenant: platform.id)

      assert org == platform.id
    end

    test "the buffered store writes what it collected on flush, in one write", %{admin: admin} do
      store = start_supervised!({Store, name: :lineage_store_test, flush_interval_ms: 60_000})
      Ecto.Adapters.SQL.Sandbox.allow(AshEnterprise.Repo, self(), store)

      {correlation, entries} = sync_batch(admin.tenant, rows: 20)
      Enum.each(entries, &GenServer.cast(store, {:record, &1}))

      assert %{events: 24, runs: 1, job_runs: 3} = Store.flush(store)
      assert %{events: 0} = Store.flush(store)
      assert %Run{} = Ash.get!(Run, correlation, actor: admin.actor, tenant: admin.tenant)
    end

    test "every write broadcasts on its tenant's topic", %{admin: admin} do
      Phoenix.PubSub.subscribe(AshEnterprise.PubSub, Recorder.topic(admin.tenant))
      {_correlation, entries} = sync_batch(admin.tenant)
      Recorder.write(entries)
      tenant = admin.tenant
      assert_receive {:lineage_recorded, ^tenant}
    end
  end

  describe "facets stay structural" do
    test "what a real write records carries no actor, tenant or value", %{admin: admin} do
      name = "Lineage Leak #{System.unique_integer([:positive])}"
      email = "lineage-leak-#{System.unique_integer([:positive])}@example.test"
      person!(admin, email, name)

      jobs = read(Job, admin)
      assert Enum.any?(jobs, &String.starts_with?(&1.label, "canonical.person."))

      rows = jobs ++ read(Run, admin) ++ read(JobRun, admin)
      assert rows != []

      # organization_id is the host's own row scoping (it is how nobody reads
      # another tenant's lineage); everything else is what the event carried.
      forbidden = [admin.tenant, admin.user.id, admin.email, name, email]

      for row <- rows,
          {field, value} <- Map.from_struct(row),
          field not in [:organization_id, :__meta__, :__metadata__, :aggregates, :calculations] do
        text = inspect(value)

        for value <- forbidden,
            do: refute(text =~ value, "#{inspect(row.__struct__)}.#{field} leaks #{value}")
      end

      # ...and the host metadata did reach the store: the run is the tenant's.
      assert Enum.all?(rows, &(&1.organization_id == admin.tenant))
    end
  end

  describe "the graph" do
    test "datasets and jobs are nodes; each job's latest run is its edges", %{admin: admin} do
      {_correlation, entries} = sync_batch(admin.tenant, outcome: :fail)
      Recorder.write(entries)

      {:ok, graph} = Graph.derive(actor: admin.actor, tenant: admin.tenant)

      labels = Map.new(graph.nodes, &{&1.label, &1})
      sync = labels["ingestion.gmail.sync"]
      projection = labels["canonical.projection.gmail"]
      gmail = labels["ingestion/gmail.source"]
      sources = labels["ingestion/ingestion_source_objects"]
      messages = labels["canonical/canonical_messages"]

      assert %{kind: :job, state: :failed} = sync
      assert %{kind: :dataset} = sources

      edges = Map.new(graph.edges, &{{&1.from, &1.to}, &1.state})
      assert edges[{gmail.id, sync.id}] == :failed
      assert edges[{sync.id, sources.id}] == :failed
      assert edges[{sources.id, projection.id}] == :complete
      assert edges[{projection.id, messages.id}] == :complete
    end

    test "a failed run is a red marker that opens its run; the drawing carries no state", %{
      admin: admin
    } do
      {correlation, entries} = sync_batch(admin.tenant, outcome: :fail)
      Recorder.write(entries)

      {:ok, %{source: source, markers: markers}} =
        Diagram.diagram(%{actor: admin.actor, tenant: admin.tenant, contexts: %{}})

      assert source =~ "flowchart LR"
      assert source =~ ~s|("ingestion.gmail.sync")|
      assert source =~ ~s|[("ingestion/ingestion_source_objects")]|
      refute source =~ "failed"

      failed = Enum.find(markers, &(&1.status == :failed))
      assert failed.label =~ "ingestion.gmail.sync: failed"
      assert failed.link == {Run, correlation}
      assert Enum.any?(markers, &(&1.status == :done))

      # On the surface's wire: the danger tone is the red fill, and the
      # runs table's badge says the same.
      %{"updateDataModel" => %{"value" => value}} =
        AshA2ui.Info.build_data_model(AshEnterpriseWeb.A2ui.LineageUI,
          actor: admin.actor,
          tenant: admin.tenant
        )

      wire = value["diagram"]["graph"]["markers"] |> Map.values() |> List.flatten()
      assert Enum.any?(wire, &(&1["status"] == "failed" and &1["tone"] == "danger"))

      assert [%{"id" => ^correlation, "_badge_tone_state" => "danger"}] =
               value["records"]["table"]
    end

    test "a window and a job narrow it", %{admin: admin} do
      old = DateTime.add(DateTime.utc_now(), -3 * 86_400, :second)
      {_c, entries} = sync_batch(admin.tenant, at: old)
      Recorder.write(entries)

      calendar = Ash.UUID.generate()

      Recorder.write([
        {event(:complete, "ingestion", "calendar.sync",
           run_id: calendar,
           inputs: ["calendar.source"],
           outputs: [@sources]
         ), %{tenant: admin.tenant}},
        {event(:complete, "canonical", "calendar_event.upsert",
           run_id:
             AshEnterprise.Lineage.job_run_id(calendar, "canonical", "calendar_event.upsert"),
           correlation_id: calendar,
           outputs: [%{"namespace" => "canonical", "name" => "canonical_calendar_events"}]
         ), %{tenant: admin.tenant}}
      ])

      jobs = fn opts ->
        {:ok, graph} = Graph.derive([actor: admin.actor, tenant: admin.tenant] ++ opts)
        graph.jobs |> Enum.map(& &1.label) |> Enum.sort()
      end

      assert jobs.(window: "day") == [
               "canonical.calendar_event.upsert",
               "ingestion.calendar.sync"
             ]

      assert "ingestion.gmail.sync" in jobs.(window: "week")

      [calendar_job] =
        Job
        |> Ash.Query.filter(name == "calendar.sync")
        |> Ash.read!(actor: admin.actor, tenant: admin.tenant)

      # The calendar sync's neighbourhood: itself, and the jobs sharing its
      # datasets inside the window (the gmail sync shares the landing table).
      assert jobs.(window: "week", job_id: calendar_job.id) ==
               [
                 "canonical.projection.gmail",
                 "ingestion.calendar.sync",
                 "ingestion.gmail.sync",
                 "ingestion.source_object.land"
               ]

      assert jobs.(window: "day", job_id: calendar_job.id) == ["ingestion.calendar.sync"]
    end
  end

  describe "who may read it" do
    test "a role grant opens it; no grant, another tenant or no tenant sees nothing", %{
      admin: admin
    } do
      {correlation, entries} = sync_batch(admin.tenant)
      Recorder.write(entries)

      viewer =
        quietly(fn ->
          member!(admin, "Lineage viewer", [
            {Run, :read, :global},
            {JobRun, :read, :global},
            {Job, :read, :global}
          ])
        end)

      nobody = quietly(fn -> member!(admin, "Nothing", []) end)
      stranger = quietly(&tenant!/0)

      assert [%Run{id: ^correlation}] = read(Run, viewer)
      assert Surfaces.open?(Surfaces.fetch!(:lineage), viewer.actor)
      assert Surfaces.open?(Surfaces.fetch!(:lineage), admin.actor)

      assert [] = read(Run, nobody)
      assert [] = read(JobRun, nobody)
      refute Surfaces.open?(Surfaces.fetch!(:lineage), nobody.actor)
      assert {:ok, %{jobs: []}} = Graph.derive(actor: nobody.actor, tenant: nobody.tenant)

      assert [] = read(Run, stranger)
      assert {:ok, %{jobs: []}} = Graph.derive(actor: stranger.actor, tenant: stranger.tenant)

      # The graph always reads inside one tenant; with none it is empty.
      assert {:ok, %{jobs: []}} = Graph.derive(actor: nil, tenant: nil)
    end

    test "only the store writes", %{admin: admin} do
      assert {:error, %Ash.Error.Forbidden{}} =
               Run
               |> Ash.Changeset.for_create(
                 :record,
                 %{
                   id: Ash.UUID.generate(),
                   correlation_id: Ash.UUID.generate(),
                   job_label: "forged.job",
                   first_event_at: DateTime.utc_now(),
                   last_event_at: DateTime.utc_now()
                 },
                 actor: admin.actor,
                 tenant: admin.tenant
               )
               |> Ash.create()
    end

    test "the ACP prompt reads the same graph as the actor", %{admin: admin} do
      {_correlation, entries} = sync_batch(admin.tenant, outcome: :fail)
      Recorder.write(entries)

      text =
        AshEnterprise.Agents.Console.lineage!(:day, actor: admin.actor, tenant: admin.tenant)

      assert text =~ "Lineage, last 24 hours — 3 jobs"
      assert text =~ "1 failed"
      assert text =~ "✕ ingestion.gmail.sync — failed"
      assert text =~ ": unauthorized"

      nobody = quietly(fn -> member!(admin, "Nothing", []) end)

      # Behind the Lineage door: someone without it is neither offered the
      # command (the palette prunes on this policy) nor answered.
      assert {:error, %Ash.Error.Forbidden{}} =
               AshEnterprise.Agents.Console.lineage(:day,
                 actor: nobody.actor,
                 tenant: nobody.tenant
               )
    end
  end

  # For this test's process tree only: the transport reads both through ScopedEnv.
  defp with_backend!(poster) do
    ScopedEnv.Test.put_env(:ash_open_lineage, :http_base_url, "https://marquez.example.test")
    ScopedEnv.Test.put_env(:ash_enterprise, Transport, poster: poster)
  end

  defp counted_poster! do
    test_pid = self()

    with_backend!(fn event ->
      send(test_pid, {:posted, event})
      :ok
    end)
  end

  describe "the transport and the execution context" do
    test "a scenario event is stored labelled and never posted", %{admin: admin} do
      counted_poster!()
      correlation = Ash.UUID.generate()

      event =
        event(:complete, "planning", "solve_check",
          run_id: AshOpenLineage.run_id(correlation, "planning", "solve_check"),
          correlation_id: correlation
        )

      assert :ok =
               Transport.send(event, %{tenant: admin.tenant, execution_context: :scenario})

      refute_received {:posted, _}

      run = Ash.get!(Run, correlation, actor: admin.actor, tenant: admin.tenant)
      assert run.execution_context == :scenario
    end

    for context <- [:eval, :shadow] do
      test "a #{context} event is stored labelled and never posted", %{admin: admin} do
        counted_poster!()
        correlation = Ash.UUID.generate()

        event =
          event(:complete, "quality", "case", run_id: correlation, correlation_id: correlation)

        assert :ok =
                 Transport.send(event, %{
                   tenant: admin.tenant,
                   execution_context: unquote(context)
                 })

        refute_received {:posted, _}
        run = Ash.get!(Run, correlation, actor: admin.actor, tenant: admin.tenant)
        assert run.execution_context == unquote(context)
      end
    end

    test "a live event is posted once, carrying its context, and stored labelled", %{admin: admin} do
      counted_poster!()
      correlation = Ash.UUID.generate()

      event =
        event(:complete, "planning", "solve_check",
          run_id: correlation,
          correlation_id: correlation
        )

      assert :ok = Transport.send(event, %{tenant: admin.tenant, execution_context: :live})

      assert_receive {:posted,
                      %{
                        "run" => %{
                          "facets" => %{
                            "ashEnterpriseExecutionContext" => %{"context" => "live"}
                          }
                        }
                      }},
                     1_000

      run = Ash.get!(Run, correlation, actor: admin.actor, tenant: admin.tenant)
      assert run.execution_context == :live
    end

    test "a supplied context that is not one of the four is never assumed live", %{admin: admin} do
      counted_poster!()
      correlation = Ash.UUID.generate()

      event =
        event(:complete, "planning", "solve_check",
          run_id: correlation,
          correlation_id: correlation
        )

      assert :ok = Transport.send(event, %{tenant: admin.tenant, execution_context: :sandbox})

      refute_received {:posted, _}
      run = Ash.get!(Run, correlation, actor: admin.actor, tenant: admin.tenant)
      assert run.execution_context == nil
    end

    test "an unlabelled event keeps the pre-stamp behaviour and is stored unlabelled", %{
      admin: admin
    } do
      counted_poster!()
      correlation = Ash.UUID.generate()

      event =
        event(:complete, "ingestion", "gmail.sync",
          run_id: correlation,
          correlation_id: correlation
        )

      assert :ok = Transport.send(event, %{tenant: admin.tenant})

      assert_receive {:posted, _event}, 1_000
      run = Ash.get!(Run, correlation, actor: admin.actor, tenant: admin.tenant)
      assert run.execution_context == nil
    end
  end

  defp walk(admin, opts),
    do: Query.walk([actor: admin.actor, tenant: admin.tenant] ++ opts)

  defp job_id!(admin, name) do
    [job] =
      Job
      |> Ash.Query.filter(name == ^name)
      |> Ash.read!(actor: admin.actor, tenant: admin.tenant)

    job.id
  end

  describe "the walk" do
    test "a run gives its jobs and the datasets each read and wrote", %{admin: admin} do
      {correlation, entries} = sync_batch(admin.tenant)
      Recorder.write(entries)

      {:ok, walk} = walk(admin, focus: {:run, correlation})
      run = "run:" <> correlation
      sync = "job:" <> job_id!(admin, "gmail.sync")
      projection = "job:" <> job_id!(admin, "projection.gmail")
      sources = "dataset:ingestion/ingestion_source_objects"
      messages = "dataset:canonical/canonical_messages"

      assert [%{id: ^run, kind: :run, state: :complete} | _rest] = walk.nodes
      ids = Enum.map(walk.nodes, & &1.id)
      assert sync in ids and projection in ids and sources in ids and messages in ids

      edges = MapSet.new(walk.edges, &{&1.from, &1.to, &1.kind})
      assert {run, sync, :step} in edges
      assert {run, projection, :step} in edges
      assert {sync, sources, :output} in edges
      assert {sources, projection, :input} in edges
      assert {projection, messages, :output} in edges
      refute walk.cut?
    end

    test "a dataset that nothing recorded writes is unresolved, and said", %{admin: admin} do
      {correlation, entries} = sync_batch(admin.tenant)
      Recorder.write(entries)

      {:ok, walk} = walk(admin, focus: {:run, correlation})

      [gmail] = Enum.filter(walk.nodes, &(&1.kind == :dataset and &1.label =~ "gmail.source"))
      assert %{unresolved: true, gap: :not_recorded} = gmail
      assert [%{kind: :not_recorded, of: of, detail: detail}] = walk.gaps
      assert of == gmail.id
      assert detail == "Nothing recorded in this window writes #{gmail.label}."
      assert walk.status == :incomplete

      # What the walk's jobs write is resolved.
      assert %{unresolved: false} =
               Enum.find(walk.nodes, &(&1.id == "dataset:ingestion/ingestion_source_objects"))
    end

    test "a bound reached is a cut, and says where it stopped", %{admin: admin} do
      {_correlation, entries} = sync_batch(admin.tenant)
      Recorder.write(entries)
      projection = job_id!(admin, "projection.gmail")

      {:ok, walk} = walk(admin, focus: {:job, projection}, max_depth: 0)
      assert walk.cut?
      assert walk.status == :incomplete
      assert [%{kind: :cut, detail: detail}] = Enum.filter(walk.gaps, &(&1.kind == :cut))
      assert detail == "Stopped at depth 0 of 0 and #{walk.bounds.node_count} of 100 nodes."

      assert Enum.map(Enum.filter(walk.nodes, &(&1.kind == :job)), & &1.id) == [
               "job:" <> projection
             ]

      {:ok, deeper} = walk(admin, focus: {:job, projection})
      refute deeper.cut?
      assert length(Enum.filter(deeper.nodes, &(&1.kind == :job))) == 3
      assert deeper.bounds.depth == 1

      {:ok, small} = walk(admin, focus: {:job, projection}, max_nodes: 3)
      assert small.cut?
      assert small.bounds.node_count == 3
      assert length(small.nodes) == 3
      assert [%{detail: "Stopped at depth " <> _}] = Enum.filter(small.gaps, &(&1.kind == :cut))
    end

    test "a run or a job that is not kept is a node of its own, never an empty graph", %{
      admin: admin
    } do
      missing = Ash.UUID.generate()

      {:ok, walk} = walk(admin, focus: {:run, missing})

      assert [%{id: id, kind: :gap, unresolved: true, gap: :not_recorded}] = walk.nodes
      assert id == "run:" <> missing

      assert [%{kind: :not_recorded, of: ^id, detail: "No run is kept for this operation" <> _}] =
               walk.gaps

      assert walk.status == :incomplete

      {:ok, walk} = walk(admin, focus: {:job, missing})
      assert [%{kind: :gap, label: "A job that is not kept"}] = walk.nodes
    end

    test "a job run that started after the instant read at is not walked", %{admin: admin} do
      at = DateTime.add(DateTime.utc_now(), -3600, :second)
      {correlation, entries} = sync_batch(admin.tenant, at: at)
      Recorder.write(entries)

      {:ok, walk} = walk(admin, focus: {:run, correlation}, as_of: at)
      assert [%{label: "ingestion.gmail.sync"}] = Enum.filter(walk.nodes, &(&1.kind == :job))

      {:ok, later} = walk(admin, focus: {:run, correlation})
      assert length(Enum.filter(later.nodes, &(&1.kind == :job))) == 3
    end

    test "with no organization nothing is read, and that is said", %{admin: admin} do
      {correlation, entries} = sync_batch(admin.tenant)
      Recorder.write(entries)

      {:ok, walk} = Query.walk(actor: nil, tenant: nil, focus: {:run, correlation})
      assert walk.status == :incomplete
      assert [%{kind: :gap, unresolved: true}] = walk.nodes

      assert [%{kind: :not_recorded, detail: "No organization is set, so nothing can be read."}] =
               walk.gaps

      assert {:ok, %{nodes: [], gaps: [], status: :complete}} =
               Query.walk(actor: nil, tenant: nil)
    end

    test "a reader without the grants finds nothing kept, and no name of the tenant's", %{
      admin: admin
    } do
      {correlation, entries} = sync_batch(admin.tenant)
      Recorder.write(entries)
      nobody = quietly(fn -> member!(admin, "Nothing", []) end)

      {:ok, walk} = walk(nobody, focus: {:run, correlation})
      assert [%{kind: :gap, gap: :not_recorded}] = walk.nodes
      refute inspect(walk) =~ "gmail"
      refute inspect(walk) =~ "canonical"

      {:ok, window} = walk(nobody, focus: nil)
      assert window.nodes == []
    end
  end

  describe "the graph source" do
    defp source(admin, focus),
      do:
        GraphSource.graph(
          %{name: :lineage, surface_id: "lineage", contexts: %{focus: focus}},
          actor: admin.actor,
          tenant: admin.tenant
        )

    test "a run, a job and a dataset key each walk from there", %{admin: admin} do
      {correlation, entries} = sync_batch(admin.tenant, outcome: :fail)
      Recorder.write(entries)
      sync = job_id!(admin, "gmail.sync")

      assert {:ok, %{nodes: [%{id: run, kind: :run, tone: :danger} | _], edges: [_ | _]}} =
               source(admin, "run:" <> correlation)

      assert run == "run:" <> correlation

      assert {:ok, %{nodes: [job | _]}} = source(admin, "job:" <> sync)
      assert %{id: "job:" <> ^sync, kind: :job, tone: :danger} = job
      assert job.href == "/app/lineage?ctx%5Bjob%5D=" <> sync

      assert {:ok, %{nodes: [%{id: "dataset:canonical/canonical_messages", kind: :dataset} | _]}} =
               source(admin, "dataset:canonical/canonical_messages")

      assert {:ok, %{edges: edges}} = source(admin, "run:" <> correlation)
      assert Enum.all?(edges, &(&1.observed == true))
    end

    test "a key that names nothing walks the window's jobs", %{admin: admin} do
      {_correlation, entries} = sync_batch(admin.tenant)
      Recorder.write(entries)

      for key <- [nil, "garbage", "run:not-a-uuid", "dataset:no-slash"] do
        assert {:ok, %{nodes: nodes}} = source(admin, key)
        assert Enum.count(nodes, &(&1.kind == :job)) == 3, inspect(key)
      end
    end

    test "the keys the page selects by", %{admin: _admin} do
      id = Ash.UUID.generate()
      assert Focus.parse("run:" <> id) == {:run, id}
      assert Focus.parse("job:" <> id) == {:job, id}

      assert Focus.parse("dataset:canonical/canonical_messages") ==
               {:dataset, "canonical", "canonical_messages"}

      assert Focus.parse("run:" <> String.upcase(id)) == nil
      assert Focus.parse("dataset:a/b c") == nil
      assert Focus.parse(nil) == nil

      assert {:ok, [%Focus{id: "run:" <> ^id}]} =
               Focus |> Ash.Query.filter(id == ^("run:" <> id)) |> Ash.read()

      assert {:ok, []} = Focus |> Ash.Query.filter(id == "nothing") |> Ash.read()
    end

    test "a read that fails is an error, never an empty graph", %{admin: admin} do
      assert {:error, _reason} = walk(admin, focus: {:run, "not-a-uuid"})
    end
  end

  describe "a run's trace" do
    require OpenTelemetry.Tracer, as: Tracer

    defp send_sync(admin, correlation, type, at) do
      Transport.send(
        event(type, "ingestion", "gmail.sync", run_id: correlation, at: at),
        %{tenant: admin.tenant}
      )
    end

    defp stored_trace(admin, correlation),
      do: Ash.get!(Run, correlation, actor: admin.actor, tenant: admin.tenant).trace_id

    test "is the trace its first event was sent under", %{admin: admin} do
      correlation = Ash.UUID.generate()
      at = DateTime.utc_now()

      first =
        Tracer.with_span "first request" do
          send_sync(admin, correlation, :start, at)
          OpenTelemetry.Span.hex_trace_id(Tracer.current_span_ctx())
        end

      trace = stored_trace(admin, correlation)
      assert trace =~ ~r/\A[0-9a-f]{32}\z/
      assert trace == first

      Tracer.with_span "second request" do
        send_sync(admin, correlation, :complete, DateTime.add(at, 1, :second))
      end

      assert stored_trace(admin, correlation) == first
    end

    test "is none without a span", %{admin: admin} do
      correlation = Ash.UUID.generate()
      send_sync(admin, correlation, :complete, DateTime.utc_now())
      assert stored_trace(admin, correlation) == nil
    end

    test "is never written into the event or posted", %{admin: admin} do
      counted_poster!()
      correlation = Ash.UUID.generate()

      trace =
        Tracer.with_span "request" do
          send_sync(admin, correlation, :complete, DateTime.utc_now())
          OpenTelemetry.Span.hex_trace_id(Tracer.current_span_ctx())
        end

      assert_receive {:posted, posted}
      refute Jason.encode!(posted) =~ trace
      refute Jason.encode!(posted) =~ "trace_id"
      assert stored_trace(admin, correlation) == trace
    end
  end

  describe "a run's links out" do
    @links [
      signoz_trace_url: "https://traces.example/trace/%{trace_id}",
      glitchtip_issue_url: "https://errors.example/issues?query=correlation_id:%{correlation_id}"
    ]

    test "follow the configured templates", %{admin: _admin} do
      ScopedEnv.Test.put_env(:ash_enterprise, :observability_links, @links)
      run = %{trace_id: "abc123", correlation_id: "c-1"}

      assert Links.url(:signoz_trace_url, run) == "https://traces.example/trace/abc123"

      assert Links.url(:glitchtip_issue_url, run) ==
               "https://errors.example/issues?query=correlation_id:c-1"

      # A template whose value the run lacks makes no link.
      assert Links.url(:signoz_trace_url, %{run | trace_id: nil}) == nil
    end

    test "are none without a template", %{admin: _admin} do
      ScopedEnv.Test.put_env(:ash_enterprise, :observability_links, signoz_trace_url: nil)
      assert Links.url(:signoz_trace_url, %{trace_id: "abc123", correlation_id: "c-1"}) == nil
      assert Links.url(:glitchtip_issue_url, %{trace_id: "abc123", correlation_id: "c-1"}) == nil
    end

    test "are a run's calculations", %{admin: admin} do
      ScopedEnv.Test.put_env(:ash_enterprise, :observability_links, @links)
      {correlation, entries} = sync_batch(admin.tenant)
      Recorder.write(entries)

      run =
        Ash.get!(Run, correlation,
          actor: admin.actor,
          tenant: admin.tenant,
          load: [:trace_url, :issue_url]
        )

      assert run.trace_url == nil
      assert run.issue_url == "https://errors.example/issues?query=correlation_id:" <> correlation
    end
  end

  describe "retention" do
    test "runs and jobs past the window are deleted, their job runs with them", %{admin: admin} do
      old = DateTime.add(DateTime.utc_now(), -20 * 86_400, :second)
      {old_run, old_entries} = sync_batch(admin.tenant, at: old)
      {new_run, new_entries} = sync_batch(admin.tenant)

      old_calendar = Ash.UUID.generate()

      Recorder.write(
        old_entries ++
          new_entries ++
          [
            {event(:complete, "ingestion", "calendar.sync", run_id: old_calendar, at: old),
             %{tenant: admin.tenant}}
          ]
      )

      assert %{runs: 2, jobs: 1} = Retention.prune()

      assert [%Run{id: ^new_run}] = read(Run, admin)
      assert job_runs(old_run, admin) == %{}
      assert map_size(job_runs(new_run, admin)) == 3
      refute Enum.any?(read(Job, admin), &(&1.name == "calendar.sync"))
      assert %{runs: 0, jobs: 0} = Retention.prune()
    end
  end
end
