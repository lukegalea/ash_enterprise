defmodule AshEnterprise.Process.EventStartsTest do
  @moduledoc """
  The one-time step that holds every tenant at the process versions its events start
  (`AshEnterprise.Process.EventStarts`), before the engine asks the definition loader. What
  matters most is what it must not do: write over an open question, replace a choice, or
  delete a row somebody has touched. SYNTHETIC data only.
  """

  # One test makes a table refuse a write, which locks it.
  use AshEnterprise.DataCase, async: false

  import ExUnit.CaptureIO

  require Ash.Query

  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Bpmn.{Cursor, Definition, Dispatch, Subscription}
  alias AshEnterprise.Decisions.Definition, as: Decision
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.Process.{Binding, DecisionResolver, EventStarts, Resolver}
  alias AshEnterprise.{Release, Repo}
  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterprise.Test.Execution.{Releases, Runs}

  setup do
    platform = Seeder.seed_platform_organization()
    Resolver.forget_platform_tenant()
    on_exit(&Resolver.forget_platform_tenant/0)
    %{platform: platform.id, tenant: organization!()}
  end

  describe "the classes" do
    test "own copy and no platform copy: bound to exactly that version", %{tenant: tenant} do
      _v1 = publish!("only.ours", tenant)
      v2 = publish!("only.ours", tenant)
      subscribe!(tenant, "only.ours")

      assert [%{class: :bind, key: "only.ours"}] = EventStarts.report()
      assert bindings(tenant) == [], "a report writes nothing"

      assert {:ok, [written]} = EventStarts.apply()
      assert %{tenant: ^tenant, key: "only.ours", version: 2} = written

      assert [binding] = bindings(tenant)
      assert binding.id == written.id
      assert %{kind: :process, source: :tenant, bound_version: 2} = binding
      assert binding.target_id == v2.id
      assert EventStarts.differences() == []
    end

    test "a platform copy with the same content: bound to the tenant's own, though the versions differ",
         %{platform: platform, tenant: tenant} do
      publish!("same.content", platform, "Old")
      baseline = publish!("same.content", platform)
      own = publish!("same.content", tenant)
      assert baseline.version != own.version
      subscribe!(tenant, "same.content")

      assert [%{class: :bind}] = EventStarts.report()
      assert [%{key: "same.content"}] = EventStarts.differences()

      assert {:ok, [_written]} = EventStarts.apply()
      assert [%{source: :tenant, target_id: target}] = bindings(tenant)
      assert target == own.id
      assert EventStarts.differences() == []
    end

    test "a platform copy with other content refuses the whole apply, before any write",
         %{platform: platform, tenant: tenant} do
      publish!("diverged", platform, "Theirs")
      publish!("diverged", tenant, "Ours")
      subscribe!(tenant, "diverged")
      ready = organization!()
      publish!("ready", ready)
      subscribe!(ready, "ready")

      assert {:refused, [%{class: :platform_differs, tenant: ^tenant}]} = EventStarts.apply()
      assert bindings(tenant) == []
      assert bindings(ready) == [], "one open question stops every tenant's write"
    end

    test "no own copy refuses where the platform has one", %{platform: platform, tenant: tenant} do
      publish!("baseline.only", platform)
      subscribe!(tenant, "baseline.only")

      assert {:refused, [%{class: :no_own_copy, would_run: %{}}]} = EventStarts.apply()
      assert bindings(tenant) == []
      assert [%{key: "baseline.only"}] = EventStarts.differences()
    end

    test "a key published nowhere is reported, blocks nothing and is no difference", %{
      tenant: tenant
    } do
      subscribe!(tenant, "nowhere")
      publish!("ready", tenant)
      subscribe!(tenant, "ready")

      assert [%{class: :nothing_published, key: "nowhere"} = row, _ready] = EventStarts.report()
      assert Enum.join(EventStarts.lines([row]), "\n") =~ "nothing_published"
      assert {:ok, [%{key: "ready"}]} = EventStarts.apply()
      assert EventStarts.differences() == []
    end

    test "a version a person or an active release chose will change, and the check says so and ends clean",
         %{platform: platform} do
      Runs.pause_queues!()
      clinic = Runs.clinic!()
      tenant = clinic.tenant

      for key <- ["person", "release"] do
        held = publish!(key, platform)
        if key == "person", do: bind!(key, :platform, held, tenant, clinic.admin.user.id)
      end

      Releases.release!(clinic, "starts.release", [%{kind: "process", key: "release"}])

      for key <- ["person", "release"] do
        publish!(key, tenant, "Ours")
        subscribe!(tenant, key)
      end

      person = "person:#{clinic.admin.user.id}"
      ours = &Enum.filter(&1, fn row -> row.tenant == tenant end)

      assert [
               %{class: :chosen, chosen_by: ^person, key: "person"},
               %{class: :chosen, chosen_by: "release:starts.release", key: "release"}
             ] = ours.(EventStarts.differences())

      said = capture_io(fn -> assert ours.(Release.check_event_starts(halt?: false)) == [] end)
      assert said =~ "Chosen by a person or a release, will change:"
      assert said =~ "chosen_by=#{person}"
      assert said =~ "chosen_by=release:starts.release"
    end

    test "a release is named before the person whose Binding it wrote over, and only for what it names",
         %{platform: platform} do
      Runs.pause_queues!()
      clinic = Runs.clinic!()
      tenant = clinic.tenant
      held = publish!("overruled", platform)
      Releases.release!(clinic, "starts.overrules", [%{kind: "process", key: "overruled"}])
      # A row that carries both: what the release put in use, and a person.
      bind!("overruled", :platform, held, tenant, clinic.admin.user.id)
      publish!("overruled", tenant, "Ours")
      subscribe!(tenant, "overruled")
      mine = fn -> Enum.filter(EventStarts.differences(), &(&1.tenant == tenant)) end

      assert [%{class: :chosen, chosen_by: "release:starts.overrules"}] = mine.()

      # Bound since to a version the active release does not name, by nobody.
      other = publish!("overruled", platform, "Later")
      [binding] = Enum.filter(bindings(tenant), &(&1.key == "overruled"))
      Binding.unbind!(binding, opts(tenant))
      bind!("overruled", :platform, other, tenant)
      assert [%{class: :binding_differs, chosen_by: nil}] = mine.()
    end

    test "a choice that goes back to an older version of the tenant's own is marked", %{
      platform: platform
    } do
      %{organization: %{id: tenant}, user: user} = people!()
      v1 = publish!("back", tenant)
      bind!("back", :tenant, v1, tenant, user.id)
      publish!("back", tenant, "Edited")
      bind!("across", :platform, publish!("across", platform), tenant, user.id)
      for _version <- 1..2, do: publish!("across", tenant, "Ours")
      for key <- ["back", "across"], do: subscribe!(tenant, key)

      assert [%{class: :chosen, key: "across"}, %{class: :chosen, key: "back"}] =
               rows = EventStarts.differences()

      assert [_clean, _header, across, back] = EventStarts.difference_lines(rows)
      assert back =~ "goes_back_to_an_older_version_of_its_own"
      refute across =~ "goes_back"
    end

    test "a Binding that differs is reported and never overwritten",
         %{platform: platform, tenant: tenant} do
      held = publish!("held", platform)
      publish!("held", tenant)
      subscribe!(tenant, "held")
      binding = bind!("held", :platform, held, tenant)

      assert [%{class: :binding_differs}] = EventStarts.report()
      assert {:ok, []} = EventStarts.apply()

      assert [kept] = bindings(tenant)
      assert {kept.id, kept.target_id} == {binding.id, held.id}
      assert [%{class: :binding_differs}] = EventStarts.differences()
    end

    test "a Binding to the version events run, and the platform's own recipes, need nothing",
         %{platform: platform, tenant: tenant} do
      bind!("settled", :tenant, publish!("settled", tenant), tenant)
      subscribe!(tenant, "settled")
      publish!("baseline", platform)
      subscribe!(platform, "baseline")

      assert [%{class: :same}, %{class: :same}] = EventStarts.report()
      assert {:ok, []} = EventStarts.apply()
      assert bindings(platform) == [], "a Binding would stop the baseline moving on"
      assert EventStarts.differences() == []
    end

    test "a key no event starts, or only a disabled subscription does, is left alone",
         %{platform: platform, tenant: tenant} do
      for key <- ["by.key", "disabled"] do
        publish!(key, platform, "Theirs")
        publish!(key, tenant, "Ours")
      end

      tenant |> subscribe!("disabled") |> Subscription.disable!(opts(tenant))

      assert EventStarts.report() == []
      assert {:ok, []} = EventStarts.apply()
      assert bindings(tenant) == []
    end

    test "a retired version whose window is not finished is still looked at", %{tenant: tenant} do
      for key <- ["before", "after"], do: publish!(key, tenant)
      subscribe!(tenant, "before", %{key: "succeeded"})
      subscribe!(tenant, "after", %{key: "succeeded"})

      assert ["after", "before"] = Enum.map(EventStarts.report(), & &1.key)
      assert {:ok, [_after, _before]} = EventStarts.apply()
    end
  end

  describe "what only a person can start" do
    test "a disabled subscription is information, until its key is settled", %{
      platform: platform,
      tenant: tenant
    } do
      publish!("switched.off", platform, "Theirs")
      own = publish!("switched.off", tenant, "Ours")
      subscription = subscribe!(tenant, "switched.off")
      Subscription.disable!(subscription, opts(tenant))

      # One held at the version it would start is not listed.
      bind!("same.off", :tenant, publish!("same.off", tenant), tenant)
      tenant |> subscribe!("same.off") |> Subscription.disable!(opts(tenant))

      assert [%{when: :enabled_again, key: "switched.off", runs: runs}] = EventStarts.by_hand()
      assert runs.id == own.id

      for command <- [&Release.bind_event_starts/1, &Release.check_event_starts/1] do
        said = capture_io(fn -> assert command.(halt?: false) == [] end)

        assert said =~
                 "if its subscription is enabled again, another version than today starts: " <>
                   "platform_differs tenant=#{tenant}"
      end

      # Enabled, it is a row like any other, and is listed once.
      Subscription
      |> Ash.get!(subscription.id, opts(tenant))
      |> Subscription.enable!(opts(tenant))

      assert [%{class: :platform_differs}] = EventStarts.report()
      assert EventStarts.by_hand() == []
    end

    test "a retired version's failed events are information once its window is finished", %{
      platform: platform,
      tenant: tenant
    } do
      for owner <- [platform, tenant], do: publish!("failed.once", owner, "Of #{owner}")
      publish!("next", tenant)
      old = subscribe!(tenant, "failed.once", %{key: "failed.recipe"})
      event = an_event!(tenant)
      subscribe!(tenant, "next", %{key: "failed.recipe"})
      finish_window!(tenant)
      assert ["next"] = Enum.map(EventStarts.report(), & &1.key)
      assert EventStarts.by_hand() == [], "nothing failed under it"

      record!(old, event, :failed, tenant)
      assert [%{when: :redriven, key: "failed.once"}] = rows = EventStarts.by_hand()
      assert [_why, line] = EventStarts.by_hand_lines(rows)
      assert line =~ "if its failed events are driven again, another version than today starts: "
      assert {:ok, [%{key: "next"}]} = EventStarts.apply()

      # Driven again and started: nothing is left to drive.
      record!(old, event, :skipped, tenant)
      assert EventStarts.by_hand() == []
    end
  end

  describe "what only a person can start, act by act" do
    setup %{platform: platform, tenant: tenant} do
      for owner <- [platform, tenant], do: publish!("act", owner, "Of #{owner}")
      publish!("next", tenant)
      :ok
    end

    test "a retired version switched off in its window, once enabled", %{tenant: tenant} do
      old = subscribe!(tenant, "act", %{key: "act.recipe"})
      Subscription.disable!(old, opts(tenant))
      subscribe!(tenant, "next", %{key: "act.recipe"})

      assert [%{key: "next"}] = EventStarts.report()

      assert [%{when: :enabled_again, key: "act", class: :platform_differs}] =
               EventStarts.by_hand()

      finish_window!(tenant)
      assert EventStarts.by_hand() == [], "nothing is left for it to start"
    end

    test "a retired version switched off with failed events, once enabled and driven", %{
      tenant: tenant
    } do
      old = subscribe!(tenant, "act", %{key: "act.recipe"})
      event = an_event!(tenant)
      Subscription.disable!(old, opts(tenant))
      subscribe!(tenant, "next", %{key: "act.recipe"})
      finish_window!(tenant)
      record!(old, event, :failed, tenant)

      assert [%{when: :enabled_and_redriven, key: "act"}] = rows = EventStarts.by_hand()
      assert [_header, line] = EventStarts.by_hand_lines(rows)

      assert line =~
               "if its subscription is enabled and its failed events driven, another version"
    end

    test "a draft, once published", %{tenant: tenant} do
      draft!(tenant, "act")
      assert [%{when: :published, key: "act"}] = rows = EventStarts.by_hand()
      assert [_header, line] = EventStarts.by_hand_lines(rows)
      assert line =~ "if its draft subscription is published, another version than today starts: "
    end

    test "an own copy nothing holds, which the platform's next publish would replace", %{
      tenant: tenant
    } do
      publish!("ours.only", tenant)
      tenant |> subscribe!("ours.only") |> Subscription.disable!(opts(tenant))

      assert [%{when: :enabled_again, class: :bind}] = rows = EventStarts.by_hand()
      assert [_header, line] = EventStarts.by_hand_lines(rows)
      assert line =~ "today's version starts, until the platform publishes one: bind"
      assert EventStarts.differences() == []
    end

    test "a route that cannot be read is not said to change", %{tenant: tenant} do
      route!(tenant, ["tier"])

      Subscription
      |> Ash.Query.for_read(:read, %{}, opts(tenant))
      |> Ash.read_one!()
      |> Subscription.disable!(opts(tenant))

      assert [_header, line] = EventStarts.by_hand_lines(EventStarts.by_hand())
      assert line =~ "which version starts cannot be told: undetermined"
      refute line =~ "another version"
    end
  end

  describe "a decision route" do
    test "every process its table names is looked at, and the subscription's own", %{
      tenant: tenant
    } do
      for key <- ["route.a", "route.b", "route.fallback"], do: publish!(key, tenant)
      route!(tenant, [~s("route.a"), ~s("route.b"), "null"], process_key: "route.fallback")

      assert {:ok, written} = EventStarts.apply()
      assert Enum.map(written, & &1.key) == ["route.a", "route.b", "route.fallback"]
    end

    test "one whose processes cannot be read refuses, and is a difference to the check", %{
      tenant: tenant
    } do
      publish!("route.a", tenant)
      decision = route!(tenant, [~s("route.a"), "tier"])

      assert {:refused, [%{class: :undetermined, decision: ^decision, key: nil} = row]} =
               EventStarts.apply()

      assert bindings(tenant) == []
      assert [%{class: :undetermined}] = EventStarts.differences()
      assert Enum.join(EventStarts.lines([row]), "\n") =~ "disable it, or publish its decision"
    end

    test "the output's default entry is one of its processes", %{tenant: tenant} do
      for key <- ["route.a", "route.default"], do: publish!(key, tenant)
      key = route!(tenant, [~s("route.a")], default: ~s("route.default"))

      assert {:ok, %{outputs: %{"process_key" => "route.default"}}} =
               DecisionResolver.decide(key, %{"tier" => "none"}, %{tenant: tenant})

      assert {:ok, written} = EventStarts.apply()
      assert Enum.map(written, & &1.key) == ["route.a", "route.default"]
    end

    # The engine reads what `DecisionResolver` answers, so each case first asks it.
    test "one output answers under the decision's name, not under its own", %{tenant: tenant} do
      for key <- ["route.a", "route.fallback"], do: publish!(key, tenant)

      for {decision, output, answered, looked_at} <- [
            {"process_key", "target", "route.a", ["route.a", "route.fallback"]},
            {"Route", "process_key", nil, ["route.fallback"]}
          ] do
        owner = organization!()
        for key <- ["route.a", "route.fallback"], do: publish!(key, owner)

        key =
          route!(owner, [~s("route.a")],
            process_key: "route.fallback",
            xml: one_output(decision, output)
          )

        assert {:ok, %{outputs: outputs}} =
                 DecisionResolver.decide(key, %{"tier" => "1"}, %{tenant: owner})

        assert outputs["process_key"] == answered
        rows = Enum.filter(EventStarts.report(), &(&1.tenant == owner))
        assert Enum.map(rows, & &1.key) == looked_at
      end
    end

    # A context is passed on as it is, so it names the process whatever the output is called.
    test "one output that can answer a context refuses, by whichever name or entry", %{
      tenant: tenant
    } do
      publish!("cx", tenant)
      context = ~s({process_key: "cx"})
      later = ~s(if tier = "1" then #{context} else null)

      for output <- ["process_key", "route"],
          {entry, default, tier} <- [
            {context, nil, "1"},
            {later, nil, "1"},
            {~s("plain"), context, "none"}
          ] do
        owner = organization!()
        xml = one_output("Route", output, [entry], default)
        decision = route!(owner, [], xml: xml)

        assert {:ok, %{outputs: %{"process_key" => "cx"}}} =
                 DecisionResolver.decide(decision, %{"tier" => tier}, %{tenant: owner})

        rows = Enum.filter(EventStarts.report(), &(&1.tenant == owner))
        assert [%{class: :undetermined, decision: ^decision}] = rows
      end

      assert {:refused, [_ | _]} = EventStarts.apply()
      assert length(EventStarts.unexplained(EventStarts.differences())) == 6
    end

    test "one output of plain values names no process", %{tenant: tenant} do
      publish!("own", tenant)
      xml = one_output("Route", "route", [~s("a"), "12", "true", "null"], ~s("b"))
      route!(tenant, [], process_key: "own", xml: xml)
      assert [%{key: "own", class: :bind}] = EventStarts.report()
    end

    test "every other shape it cannot be sure of refuses" do
      table = routing([~s("route.a")], nil)

      literal =
        ~s(<literalExpression id="l"><text>{process_key: "route.a"}</text></literalExpression>)

      # Its id sorts after the table's: a reader of the first decision would find the table.
      second =
        ~s(<decision id="unread" name="Other"><variable id="var_other" name="Other"/>) <>
          String.replace(literal, ~s(id="l"), ~s(id="l2")) <> "</decision>"

      shapes = [
        nested: one_output("Route", "route", [~s({route: {process_key: "route.a"}})], nil),
        variable: one_output("Route", "route", ["tier"], nil),
        call: one_output("Route", "route", [~s|upper case("a")|], nil),
        list: one_output("Route", "route", [~s(["a"])], nil),
        collect: String.replace(table, ~s(hitPolicy="FIRST"), ~s(hitPolicy="COLLECT")),
        no_table: String.replace(table, ~r/<decisionTable.*<\/decisionTable>/s, literal),
        twice: String.replace(table, ~s(name="why"), ~s(name="process_key")),
        several: String.replace(table, "</definitions>", second <> "</definitions>")
      ]

      for {shape, xml} <- shapes do
        owner = organization!()
        route!(owner, [], xml: xml)
        rows = Enum.filter(EventStarts.report(), &(&1.tenant == owner))
        assert [{shape, :undetermined}] == Enum.map(rows, &{shape, &1.class})
      end
    end

    test "an output with a label and no name is read by its label, as the engine does", %{
      tenant: tenant
    } do
      publish!("route.a", tenant)
      table = routing([~s("route.a")], nil)
      xml = String.replace(table, ~s(name="process_key"), ~s(label="process_key"))
      key = route!(tenant, [], xml: xml)

      assert {:ok, %{outputs: %{"process_key" => "route.a"}}} =
               DecisionResolver.decide(key, %{"tier" => "1"}, %{tenant: tenant})

      assert [%{key: "route.a", class: :bind}] = EventStarts.report()
    end

    test "spaces around an output's name are not part of it, as for the engine", %{
      tenant: tenant
    } do
      publish!("route.a", tenant)
      table = routing([~s("route.a")], nil)
      xml = String.replace(table, ~s(name="process_key"), ~s(name=" process_key "))
      key = route!(tenant, [], xml: xml)

      assert {:ok, %{outputs: %{"process_key" => "route.a"}}} =
               DecisionResolver.decide(key, %{"tier" => "1"}, %{tenant: tenant})

      assert [%{key: "route.a", class: :bind}] = EventStarts.report()
    end

    test "a default counts only where every output has one", %{tenant: tenant} do
      for key <- ["route.a", "route.default"], do: publish!(key, tenant)
      table = routing([~s("route.a")], ~s("route.default"))

      xml =
        String.replace(
          table,
          ~r/(name="why"[^>]*>)<defaultOutputEntry>.*?<\/defaultOutputEntry>/,
          "\\1"
        )

      key = route!(tenant, [], xml: xml)

      assert {:ok, %{outputs: outputs}} =
               DecisionResolver.decide(key, %{"tier" => "none"}, %{tenant: tenant})

      assert outputs["process_key"] == nil
      assert ["route.a"] = Enum.map(EventStarts.report(), & &1.key)
    end
  end

  describe "apply" do
    test "twice writes once", %{tenant: tenant} do
      publish!("twice", tenant)
      subscribe!(tenant, "twice")

      assert {:ok, [_one]} = EventStarts.apply()
      before = bindings(tenant)
      assert {:ok, []} = EventStarts.apply()
      assert bindings(tenant) == before
    end

    test "binds the version published after the report", %{tenant: tenant} do
      publish!("moving", tenant)
      subscribe!(tenant, "moving")
      assert [%{runs: %{version: 1}}] = EventStarts.report()

      v2 = publish!("moving", tenant, "Edited")

      assert {:ok, [%{version: 2}]} = EventStarts.apply()
      assert [%{target_id: target}] = bindings(tenant)
      assert target == v2.id
    end

    # The second working out is only worth doing under the lock: a version published between it
    # and the write would not be the one bound.
    test "takes the tenant's audit lock before it works the tenant out again", %{tenant: tenant} do
      publish!("locked", tenant)
      subscribe!(tenant, "locked")
      me = self()
      handler = "event-starts-#{unique()}"

      :telemetry.attach(
        handler,
        [:ash_enterprise, :repo, :query],
        fn _event, _measures, %{query: query}, _config ->
          if self() == me, do: send(me, {:query, query})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)
      assert {:ok, [_written]} = EventStarts.apply()
      :telemetry.detach(handler)

      steps =
        Enum.flat_map(queries(), fn query ->
          cond do
            query =~ "pg_advisory_xact_lock" -> [:lock]
            query =~ ~s(FROM "bpmn_subscriptions") -> [:read]
            query =~ ~s(INSERT INTO "process_bindings") -> [:write]
            true -> []
          end
        end)

      # The write takes the lock again, for its own audit event.
      assert [:read, :lock, :read | _write] = Enum.dedup(steps)
    end

    test "a version published after it is what the check finds, and a second run leaves it", %{
      tenant: tenant
    } do
      publish!("late", tenant)
      subscribe!(tenant, "late")
      assert {:ok, [_written]} = EventStarts.apply()

      publish!("late", tenant, "Edited")

      assert [%{class: :binding_differs, runs: %{version: 2}, would_run: %{version: 1}}] =
               EventStarts.differences()

      assert {:ok, []} = EventStarts.apply()
      assert [%{bound_version: 1}] = bindings(tenant)
    end

    test "a tenant that fails gets nothing, and what the others got is still listed" do
      [first, second] = Enum.sort([organization!(), organization!()])

      for tenant <- [first, second], key <- ["fail.a", "fail.b"] do
        publish!(key, tenant)
        subscribe!(tenant, key)
      end

      Repo.query!("""
      ALTER TABLE process_bindings ADD CONSTRAINT refuse_one
      CHECK (organization_id <> '#{second}' OR key <> 'fail.b')
      """)

      me = self()
      said = &send(me, {:written, &1, bindings(first)})
      assert {:stopped, written, ^second, _reason} = result = EventStarts.apply(said)
      # Told once, when the first tenant was done and the second not begun.
      assert_received {:written, ^written, [_, _]}
      refute_received {:written, _written, _bindings}
      assert Enum.map(written, &{&1.tenant, &1.key}) == [{first, "fail.a"}, {first, "fail.b"}]
      assert bindings(second) == [], "one transaction per tenant"

      assert [stopped, kept] = EventStarts.apply_lines(result)
      assert stopped =~ "Stopped at tenant=#{second}"
      assert kept =~ "2 written before it"
    end

    test "a tenant whose answer opens up meanwhile gets nothing", %{platform: platform} do
      [first, second] = Enum.sort([organization!(), organization!()])

      for tenant <- [first, second] do
        publish!("opens", tenant, "Ours")
        subscribe!(tenant, "opens")
      end

      # The platform publishes other content once the first tenant's row is written.
      me = self()
      handler = "event-starts-#{unique()}"

      :telemetry.attach(
        handler,
        [:ash_enterprise, :repo, :query],
        fn _event, _measures, %{query: query}, _config ->
          if self() == me and query =~ ~s(INSERT INTO "process_bindings") do
            :telemetry.detach(handler)
            publish!("opens", platform, "Theirs")
          end
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      assert {:stopped, [%{tenant: ^first}], ^second, {:undecided, [row]}} =
               result = EventStarts.apply()

      assert row.class == :platform_differs
      assert bindings(second) == []
      assert Enum.join(EventStarts.apply_lines(result), "\n") =~ "it has changed since"
    end

    test "each row is audited, as the migration system actor", %{tenant: tenant} do
      publish!("audited", tenant)
      subscribe!(tenant, "audited")
      assert {:ok, [%{id: id}]} = EventStarts.apply()

      assert [event] =
               EventLog
               |> Ash.Query.for_read(:read, %{}, opts(tenant))
               |> Ash.Query.filter(resource == ^Binding and record_id == ^id)
               |> Ash.read!()

      assert event.action == :hold_running
      assert event.metadata["system_actor"] == "migration"
    end
  end

  describe "choose" do
    setup do
      %{organization: %{id: tenant}, user: user} = people!()
      %{tenant: tenant, person: user.id}
    end

    test "settles a row either way, as the person, through the release", %{
      platform: platform,
      tenant: tenant,
      person: person
    } do
      theirs = publish!("open", platform, "Theirs")
      ours = publish!("open", tenant, "Ours")
      subscribe!(tenant, "open")
      assert {:refused, [row]} = EventStarts.apply()
      assert Enum.join(EventStarts.lines([row]), "\n") =~ "Release.choose_event_start("

      for {version, source, class} <- [{theirs, :platform, :chosen}, {ours, :tenant, :same}] do
        said = capture_io(fn -> Release.choose_event_start(tenant, version.id, person) end)
        assert said =~ "process=open version=1 by=person:#{person}"
        assert [%{source: ^source, bound_by_id: ^person, target_id: target}] = bindings(tenant)
        assert target == version.id
        assert [%{class: ^class}] = EventStarts.report()
      end

      assert {:ok, []} = EventStarts.apply()
    end

    test "over a row that is there, who, when and the origin are the new choice's", %{
      platform: platform,
      tenant: tenant,
      person: person
    } do
      theirs = publish!("again", platform, "Theirs")
      ours = publish!("again", tenant, "Ours")

      fork = %{kind: :process, key: "again", source: :tenant, forked_from_version: 7}
      fork = Map.merge(fork, %{target_id: ours.id, bound_version: 1, bound_by_id: person})
      first = Binding.bind!(fork, opts(tenant))

      assert {:ok, same_copy} = EventStarts.choose(tenant, ours.id, person)
      assert same_copy.id == first.id
      assert DateTime.after?(same_copy.bound_at, first.bound_at)
      assert same_copy.forked_from_version == 7

      assert {:ok, platforms} = EventStarts.choose(tenant, theirs.id, person)
      assert DateTime.after?(platforms.bound_at, same_copy.bound_at)
      assert platforms.forked_from_version == nil

      # Without the field at all, as a release binds.
      unnamed = Map.drop(fork, [:bound_by_id, :forked_from_version])
      nobody = Binding.bind!(unnamed, opts(tenant))
      assert {nobody.id, nobody.bound_by_id} == {first.id, nil}
    end

    test "refuses what is not the tenant's to choose, and writes nothing", %{
      tenant: tenant,
      person: person
    } do
      ours = publish!("open", tenant)
      draft = Definition.create!(%{key: "d", name: "d", xml: xml("D")}, opts(tenant))
      elsewhere = publish!("open", organization!())
      stranger = people!().user
      left = DailyFixtures.member!(DailyFixtures.tenant!(), "Left", [])
      left_opts = [actor: SystemActor.seed(), tenant: left.tenant]
      theirs = publish!("open", left.tenant)
      assert {:ok, _while_active} = EventStarts.choose(left.tenant, theirs.id, left.user.id)
      left.user |> Ash.Changeset.for_update(:deactivate, %{}, left_opts) |> Ash.update!()

      assert {:error, said} = EventStarts.choose(left.tenant, theirs.id, left.user.id)
      assert said =~ "no active person of the tenant"

      for {version, who, reason} <- [
            {draft.id, person, "no published process version"},
            {elsewhere.id, person, "no published process version"},
            {ours.id, stranger.id, "no active person of the tenant"},
            {ours.id, "typo", "is not an id"}
          ] do
        assert {:error, said} = EventStarts.choose(tenant, version, who)
        assert said =~ reason
      end

      assert bindings(tenant) == []
    end
  end

  describe "rollback" do
    test "deletes what apply wrote", %{tenant: tenant} do
      publish!("undo", tenant)
      subscribe!(tenant, "undo")
      assert {:ok, [%{id: id}]} = EventStarts.apply()

      assert EventStarts.rollback([id]) == %{deleted: [id], kept: []}
      assert bindings(tenant) == []
    end

    test "keeps a row somebody has changed, or chosen again, since", %{tenant: tenant} do
      v1 = publish!("changed", tenant)
      subscribe!(tenant, "changed")
      chosen = publish!("chosen", tenant)
      subscribe!(tenant, "chosen")
      assert {:ok, written} = EventStarts.apply()
      ids = Enum.map(written, & &1.id)

      v2 = publish!("changed", tenant, "Edited")
      bind!("changed", :tenant, v2, tenant)
      bind!("chosen", :tenant, chosen, tenant)

      assert %{deleted: [], kept: kept} = EventStarts.rollback(ids)
      assert Enum.map(kept, &elem(&1, 0)) == ids
      assert length(bindings(tenant)) == 2
      assert v1.id not in Enum.map(bindings(tenant), & &1.target_id)
    end

    test "keeps a Binding this step did not write, and says so of an id that is none", %{
      tenant: tenant
    } do
      theirs = bind!("theirs", :tenant, publish!("theirs", tenant), tenant)
      missing = Ecto.UUID.generate()

      assert %{deleted: [], kept: [{id, reason}, {^missing, no_such}, {"typo", no_id}]} =
               EventStarts.rollback([theirs.id, missing, "typo"])

      assert no_id == "it is not an id as `apply` prints them"

      assert id == theirs.id
      assert reason =~ "not written by this step"
      assert no_such =~ "no such Binding"
      assert [_still_there] = bindings(tenant)
    end
  end

  describe "hold_running" do
    test "reaches the people bind reaches, and nobody else" do
      admin = DailyFixtures.tenant!()
      tenant = admin.tenant
      builder = DailyFixtures.member!(admin, "Held builder", [])
      DailyFixtures.make_builder!(builder.user, tenant)
      reader = DailyFixtures.member!(admin, "Held reader", [{Binding, :read, :global}])
      writer = DailyFixtures.member!(admin, "Held writer", [{Binding, :write, :global}])
      creator = DailyFixtures.member!(admin, "Held creator", [{Binding, :create, :global}])

      people = [
        admin: admin.actor,
        builder: DailyFixtures.actor(builder.user),
        reader: reader.actor,
        writer: writer.actor,
        creator: creator.actor,
        nobody: nil
      ]

      allowed = fn action ->
        for {name, actor} <- people,
            Ash.can?({Binding, action}, actor, tenant: tenant),
            do: name
      end

      assert allowed.(:bind) == [:admin, :creator]
      assert allowed.(:hold_running) == allowed.(:bind)
    end

    test "never replaces a Binding, and refuses a version that is not the one running",
         %{platform: platform, tenant: tenant} do
      v1 = publish!("guarded", tenant)
      v2 = publish!("guarded", tenant)
      elsewhere = publish!("guarded", organization!())
      baseline = publish!("guarded", platform)

      for %{id: id} <- [v1, elsewhere, baseline] do
        assert {:error, error} = Binding.hold_running(id, opts(tenant))
        assert Exception.message(error) =~ "not the latest published version"
      end

      assert {:ok, %{id: id}} = Binding.hold_running(v2.id, opts(tenant))
      assert {:error, %Ash.Error.Invalid{}} = Binding.hold_running(v2.id, opts(tenant))
      assert [%{id: ^id}] = bindings(tenant)
    end
  end

  describe "the commands" do
    test "report, apply, check and rollback through the release", %{tenant: tenant} do
      publish!("release", tenant)
      subscribe!(tenant, "release")

      assert capture_io(fn -> Release.bind_event_starts() end) =~ "bind tenant=#{tenant}"
      assert bindings(tenant) == []

      applied = capture_io(fn -> Release.bind_event_starts(apply: true) end)
      assert [%{id: id}] = bindings(tenant)
      assert applied =~ "written #{id}"
      assert capture_io(fn -> Release.check_event_starts() end) =~ "keeps its version"
      assert capture_io(fn -> Release.rollback_event_starts([id]) end) =~ "deleted #{id}"
    end

    test "the task exits non-zero on a refusal, a difference and a kept row",
         %{platform: platform, tenant: tenant} do
      publish!("task", platform)
      subscribe!(tenant, "task")

      for argv <- [["--apply"], ["--check"], ["--rollback", Ecto.UUID.generate()]] do
        capture_io(fn -> assert catch_exit(task(argv)) == {:shutdown, 1} end)
      end

      assert capture_io(fn -> task([]) end) =~ "no_own_copy"
      assert_raise Mix.Error, fn -> task(["--apply", "--check"]) end
      assert bindings(tenant) == []
    end
  end

  defp task(argv), do: Mix.Tasks.AshEnterprise.Bpmn.EventStarts.run(argv)

  defp opts(tenant), do: [actor: SystemActor.process(), tenant: tenant]
  defp unique, do: System.unique_integer([:positive])

  defp organization!, do: people!().organization.id

  defp people! do
    Seeder.seed_tenant(
      unique_name: "starts-#{unique()}",
      email: "starts-#{unique()}@example.com"
    )
  end

  defp publish!(key, tenant, name \\ "Plain") do
    %{key: key, name: key, xml: xml(name)}
    |> Definition.create!(opts(tenant))
    |> Definition.publish!(opts(tenant))
  end

  defp subscribe!(tenant, process_key, attrs \\ %{}),
    do: tenant |> draft!(process_key, attrs) |> Subscription.publish!(opts(tenant))

  defp draft!(tenant, process_key, attrs \\ %{}) do
    %{
      key: "starts.#{unique()}",
      match_resource: "AshEnterprise.Credentialing.Credential",
      match_action: :record,
      match_action_type: :create,
      process_key: process_key
    }
    |> Map.merge(attrs)
    |> Subscription.create!(opts(tenant))
  end

  # A routing decision whose rules answer `entries` under `process_key`.
  defp route!(tenant, entries, attrs \\ []) do
    key = "starts.route.#{unique()}"

    %{key: key, name: key, xml: attrs[:xml] || routing(entries, attrs[:default])}
    |> Decision.create!(opts(tenant))
    |> Decision.publish!(opts(tenant))

    bind_decision!(key, tenant)

    subscribe!(tenant, attrs[:process_key], %{route_kind: :decision, decision_key: key})
    key
  end

  defp bind_decision!(key, tenant) do
    [decision] = Decision.latest_published!(key, opts(tenant))

    Binding.bind!(
      %{kind: :decision, key: key, source: :tenant, target_id: decision.id, bound_version: 1},
      opts(tenant)
    )
  end

  defp bind!(key, source, target, tenant, person \\ nil) do
    Binding.bind!(
      %{
        kind: :process,
        key: key,
        source: source,
        target_id: target.id,
        bound_version: target.version,
        bound_by_id: person
      },
      opts(tenant)
    )
  end

  defp bindings(tenant) do
    Binding
    |> Ash.Query.for_read(:for_kind, %{kind: :process}, opts(tenant))
    |> Ash.Query.sort(:key)
    |> Ash.read!()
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

  defp queries do
    receive do
      {:query, query} -> [query | queries()]
    after
      0 -> []
    end
  end

  # Something in the tenant's log for a dispatch to be about.
  defp an_event!(tenant) do
    publish!("noise.#{unique()}", tenant)

    EventLog
    |> Ash.Query.for_read(:read, %{}, opts(tenant))
    |> Ash.Query.sort(sequence: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read_one!()
  end

  # The sweep has passed everything the tenant's log holds.
  defp finish_window!(tenant) do
    %{sequence: sequence} = an_event!(tenant)

    Cursor
    |> Ash.Query.for_read(:read, %{}, opts(tenant))
    |> Ash.read_one!()
    |> Ash.Changeset.for_update(:advance, %{last_sequence: sequence}, opts(tenant))
    |> Ash.update!()
  end

  defp record!(subscription, event, status, tenant) do
    Dispatch
    |> Ash.Changeset.for_create(
      :create,
      %{
        subscription_id: subscription.id,
        event_id: event.id,
        event_sequence: event.sequence,
        event_occurred_at: event.occurred_at,
        kind: :start,
        status: status,
        reason: :no_definition
      },
      opts(tenant) ++ [authorize?: false]
    )
    |> Ash.create!()
  end

  # A table with one output: a decision called `decision` whose output is called `output`.
  defp one_output(decision, output, entries \\ [~s("route.a")], default \\ nil) do
    entries
    |> routing(default)
    |> String.replace(~s(name="process_key"), ~s(name="#{output}"))
    |> String.replace(~s(name="Route"), ~s(name="#{decision}"))
    |> String.replace(~r/<output id="out_why".*\n/, "")
    |> String.replace(~r/<outputEntry id="why_.*\n/, "")
  end

  defp default_entry(nil), do: ""
  defp default_entry(text), do: "<defaultOutputEntry><text>#{text}</text></defaultOutputEntry>"

  defp routing(entries, default) do
    rules =
      entries
      |> Enum.with_index(1)
      |> Enum.map_join("\n", fn {entry, n} ->
        """
        <rule id="rule_#{n}">
          <inputEntry id="in_#{n}"><text>"#{n}"</text></inputEntry>
          <outputEntry id="process_#{n}"><text>#{entry}</text></outputEntry>
          <outputEntry id="why_#{n}"><text>"rule #{n}"</text></outputEntry>
        </rule>
        """
      end)

    """
    <?xml version="1.0" encoding="UTF-8"?>
    <definitions xmlns="https://www.omg.org/spec/DMN/20230324/MODEL/"
                 id="routing" name="Routing" namespace="https://example.com/dmn/routing">
      <inputData id="input_tier" name="tier">
        <variable id="var_tier" name="tier" typeRef="string"/>
      </inputData>
      <decision id="route" name="Route">
        <variable id="var_route" name="Route"/>
        <informationRequirement id="req_tier"><requiredInput href="#input_tier"/></informationRequirement>
        <decisionTable id="table" hitPolicy="FIRST">
          <input id="clause_tier" label="Tier">
            <inputExpression id="expr_tier" typeRef="string"><text>tier</text></inputExpression>
          </input>
          <output id="out_process" name="process_key" typeRef="string">#{default_entry(default)}</output>
          <output id="out_why" name="why" typeRef="string">#{default_entry(default && ~s("default"))}</output>
          #{rules}
        </decisionTable>
      </decision>
    </definitions>
    """
  end
end
