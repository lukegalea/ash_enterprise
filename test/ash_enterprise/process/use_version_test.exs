defmodule AshEnterprise.Process.UseVersionTest do
  @moduledoc """
  Putting a version in use, from the page that does it (`AshEnterpriseWeb.A2ui.VersionsUI`)
  down to the `Process.Binding` it writes: who may, what it refuses, and what the question says
  before anybody confirms it.

  Most cases go through the surface's own handler, as the page's button does.
  """

  # Serial: a release pauses the Oban queues of the whole node, and the platform organization's
  # id is kept in :persistent_term.
  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.Execution.Runs, only: [clinic!: 0, pause_queues!: 0]

  require Ash.Query

  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Bpmn.{Definition, Subscription}
  alias AshEnterprise.Credentialing.Credential
  alias AshEnterprise.Decisions.Definition, as: Decision
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.Process.{Binding, Resolver, Version}
  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterprise.Test.Execution.Releases
  alias AshEnterpriseWeb.A2ui.VersionsUI

  setup do
    pause_queues!()
    on_exit(&Resolver.forget_platform_tenant/0)
    platform = Seeder.seed_platform_organization()
    Resolver.forget_platform_tenant()
    clinic = clinic!()
    %{clinic: clinic, admin: clinic.admin, tenant: clinic.tenant, platform: platform.id}
  end

  describe "putting a version in use" do
    test "records the version, whose it is, who chose it and when", ctx do
      key = key()
      v1 = process!(key, ctx.platform)
      _v2 = process!(key, ctx.platform)
      before = DateTime.utc_now()

      assert row(ctx.admin, v1).state == :not_in_use
      assert rows(ctx.admin, key) |> Enum.map(& &1.state) == [:in_use, :not_in_use]
      assert {:ok, messages} = press(ctx.admin, v1)
      assert feedback(messages) =~ "New cases of #{key} use the platform's version 1."

      assert [binding] = bindings(ctx.tenant)

      assert %{kind: :process, key: ^key, source: :platform, bound_version: 1} = binding
      assert binding.target_id == v1.id
      assert binding.bound_by_id == ctx.admin.user.id
      assert DateTime.compare(binding.bound_at, before) in [:gt, :eq]
      assert Resolver.runs(:process, key, ctx.tenant).id == v1.id

      # Another choice writes the same row again: who and when are the new ones.
      own = process!(key, ctx.tenant)
      assert {:ok, _messages} = press(ctx.admin, own)
      assert [again] = bindings(ctx.tenant)
      assert {again.id, again.source, again.target_id} == {binding.id, :tenant, own.id}
      assert DateTime.after?(again.bound_at, binding.bound_at)
    end

    test "a decision of the organization's own runs once it is put in use", ctx do
      key = key()
      own = decision!(key, ctx.tenant)
      assert Resolver.runs(:decision, key, ctx.tenant) == nil
      assert row(ctx.admin, own, :decision).state == :not_in_use

      assert {:ok, _messages} = press(ctx.admin, own, :decision)
      assert Resolver.runs(:decision, key, ctx.tenant).id == own.id
      assert %{state: :in_use, offered?: false} = row(ctx.admin, own, :decision)
    end

    test "publishing alone does not switch a bound process, and the button does", ctx do
      key = key()
      v1 = process!(key, ctx.tenant)
      _baseline = process!(key, ctx.platform)
      assert {:ok, _messages} = press(ctx.admin, v1)

      v2 = process!(key, ctx.tenant)
      assert start!(key, ctx).definition_id == v1.id
      assert row(ctx.admin, v2).state == :not_in_use_but_newer

      assert {:ok, _messages} = press(ctx.admin, v2)
      assert start!(key, ctx).definition_id == v2.id
      assert row(ctx.admin, v2).state == :in_use
      assert row(ctx.admin, v1).state == :not_in_use
    end

    test "names whose version it is when both have one of that number", ctx do
      key = key()
      own = process!(key, ctx.tenant)
      theirs = process!(key, ctx.platform)
      assert {own.version, theirs.version} == {1, 1}

      assert asked(ctx.admin, own)["title"] == "Use your organization's version 1 for #{key}?"
      assert {:ok, messages} = press(ctx.admin, own)
      assert feedback(messages) =~ "New cases of #{key} use your organization's version 1."

      assert asked(ctx.admin, theirs)["title"] == "Use the platform's version 1 for #{key}?"
      assert {:ok, messages} = press(ctx.admin, theirs)
      assert feedback(messages) =~ "New cases of #{key} use the platform's version 1."
    end

    test "keeps what the organization's copy was forked from, until the platform's is used",
         ctx do
      key = key()
      baseline = process!(key, ctx.platform)
      v1 = process!(key, ctx.tenant)
      v2 = process!(key, ctx.tenant)

      Binding.bind!(
        %{
          kind: :process,
          key: key,
          source: :tenant,
          target_id: v1.id,
          bound_version: 1,
          forked_from_version: 7
        },
        system(ctx.tenant)
      )

      assert {:ok, _messages} = press(ctx.admin, v2)
      assert [%{source: :tenant, forked_from_version: 7}] = bindings(ctx.tenant)

      assert {:ok, _messages} = press(ctx.admin, baseline)
      assert [%{source: :platform, forked_from_version: nil}] = bindings(ctx.tenant)
    end

    test "a release that overrides a person's choice takes their name and time off it", ctx do
      key = key()
      v1 = process!(key, ctx.platform)
      v2 = process!(key, ctx.platform)
      assert {:ok, _messages} = press(ctx.admin, v1)
      assert [%{bound_by_id: person} = chosen] = bindings(ctx.tenant)
      assert person == ctx.admin.user.id

      entry = %{
        "name" => key,
        "annotations" => %{"kind" => "process", "id" => v2.id, "version" => 2}
      }

      :ok = AshEnterprise.Execution.Release.Bindings.apply!([entry], [], ctx.tenant)

      assert [%{bound_by_id: nil} = released] = bindings(ctx.tenant)
      assert {released.id, released.target_id} == {chosen.id, v2.id}
      assert DateTime.after?(released.bound_at, chosen.bound_at)
    end

    test "a release keeps what the organization's copy was forked from, and clears it for the platform's",
         ctx do
      key = key()
      for _version <- 1..8, do: process!(key, ctx.platform)
      baseline = process!(key, ctx.platform)
      own = process!(key, ctx.tenant)
      later = process!(key, ctx.tenant)
      fork = %{kind: :process, key: key, source: :tenant, target_id: own.id, bound_version: 1}
      Binding.bind!(Map.put(fork, :forked_from_version, 7), system(ctx.tenant))
      assert [%{forked_from_version: 7}] = bindings(ctx.tenant)

      release = fn definition ->
        pin = %{"kind" => "process", "id" => definition.id, "version" => definition.version}
        entry = %{"name" => key, "annotations" => pin}
        :ok = AshEnterprise.Execution.Release.Bindings.apply!([entry], [], ctx.tenant)
      end

      release.(later)
      assert [%{source: :tenant, bound_version: 2}] = bindings(ctx.tenant)
      # What the catalogue says of it: "forked from platform v7, platform is now v9".
      assert [%{forked_from_version: 7, platform_version: 9, behind_by: 2}] =
               AshEnterprise.Process.Resolver.drift(ctx.tenant)

      release.(baseline)
      assert [%{source: :platform, forked_from_version: nil}] = bindings(ctx.tenant)
    end

    test "a second click writes nothing more", ctx do
      key = key()
      v1 = process!(key, ctx.platform)
      _v2 = process!(key, ctx.platform)
      %{id: id} = row(ctx.admin, v1)

      assert {:ok, _messages} = invoke(ctx.admin, id)
      assert [binding] = bindings(ctx.tenant)
      assert {:ok, _messages} = invoke(ctx.admin, id)

      assert bindings(ctx.tenant) == [binding]
      assert [_one] = events(binding, ctx.tenant)
    end
  end

  describe "it refuses" do
    test "a version retired since the page was read", ctx do
      key = key()
      v1 = process!(key, ctx.tenant)
      _v2 = process!(key, ctx.tenant)
      %{id: id} = row(ctx.admin, v1)
      Definition.retire!(v1, system(ctx.tenant))

      assert {:error, messages} = invoke(ctx.admin, id)
      assert feedback(messages) =~ "Version 1 is not published"
      assert bindings(ctx.tenant) == []
      assert rows(ctx.admin, key) |> Enum.map(& &1.version) == [2]
    end

    test "when something else is in use than the person saw", ctx do
      key = key()
      v1 = process!(key, ctx.platform)
      v2 = process!(key, ctx.platform)
      _v3 = process!(key, ctx.platform)
      %{id: seen} = row(ctx.admin, v1)

      # Somebody else chooses in between.
      assert {:ok, _messages} = press(ctx.admin, v2)
      assert {:error, messages} = invoke(ctx.admin, seen)
      assert feedback(messages) =~ "changed since you opened this page"
      assert [%{target_id: target}] = bindings(ctx.tenant)
      assert target == v2.id
    end

    test "when the platform published a newer baseline than the person saw", ctx do
      key = key()
      v1 = process!(key, ctx.platform)
      _v2 = process!(key, ctx.platform)
      %{id: seen} = row(ctx.admin, v1)
      _v3 = process!(key, ctx.platform)

      assert {:error, messages} = invoke(ctx.admin, seen)
      assert feedback(messages) =~ "changed since you opened this page"
      assert bindings(ctx.tenant) == []
    end

    test "the rows of another organization, the platform's among them", ctx do
      key = key()
      process!(key, ctx.platform)
      assert [_row] = rows(ctx.admin, key)

      theirs = %{ctx.admin | tenant: clinic!().tenant}
      assert rows(theirs, key) == []
    end

    test "another organization's version, and a draft", ctx do
      other = DailyFixtures.tenant!()
      key = key()
      _baseline = process!(key, ctx.platform)
      theirs = process!(key, other.tenant)
      draft = Definition.create!(%{key: key, name: key, xml: bpmn()}, system(ctx.tenant))

      refute theirs.id in Enum.map(rows(ctx.admin, key), & &1.definition_id)
      refute draft.id in Enum.map(rows(ctx.admin, key), & &1.definition_id)

      mark = Version.mark(nil, Resolver.runs(:process, key, ctx.tenant))
      opts = [actor: ctx.admin.actor, tenant: ctx.tenant]

      assert {:error, error} = Binding.use_version(:process, theirs.id, mark, opts)
      assert Exception.message(error) =~ "There is no such version here"
      assert {:error, _messages} = invoke(ctx.admin, Version.id(:process, theirs.id, mark))

      assert {:error, error} = Binding.use_version(:process, draft.id, mark, opts)
      assert Exception.message(error) =~ "is not published"
      assert bindings(ctx.tenant) == []
    end

    test "a choice without a tenant", ctx do
      key = key()
      v1 = process!(key, ctx.platform)
      test = self()
      handler = "no-tenant-#{key}"

      :telemetry.attach(
        handler,
        [:ash_enterprise, :repo, :query],
        fn _event, _measurements, %{query: query}, _config ->
          if self() == test, do: send(test, {:query, query})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      assert {:error, error} =
               Binding.use_version(:process, v1.id, "none",
                 actor: SystemActor.process(),
                 tenant: nil
               )

      assert Exception.message(error) =~ "Choosing a version needs a tenant"
      refute_received {:query, "SELECT" <> _lookup}
      refute_received {:query, "INSERT" <> _write}

      assert {:error, _refused} =
               Binding.use_version(:process, v1.id, "none",
                 actor: ctx.admin.actor,
                 tenant: nil
               )
    end

    test "an id nobody was given", ctx do
      for id <- ["", "process", "table.#{Ecto.UUID.generate()}.none", "process.x.none"],
          do: assert({:error, _messages} = invoke(ctx.admin, id))

      assert bindings(ctx.tenant) == []
    end
  end

  describe "who may" do
    test "exactly the people `bind` admits; nobody else is offered it or let through", ctx do
      reads = [{Definition, :read, :global}]
      builder = DailyFixtures.member!(ctx.admin, "Version builder", reads)
      DailyFixtures.make_builder!(builder.user, ctx.tenant)

      creator =
        DailyFixtures.member!(ctx.admin, "Version chooser", [{Binding, :create, :global} | reads])

      writer =
        DailyFixtures.member!(ctx.admin, "Version writer", [{Binding, :write, :global} | reads])

      people = [
        admin: ctx.admin,
        builder: %{builder | actor: DailyFixtures.actor(builder.user)},
        creator: creator,
        writer: writer
      ]

      allowed = fn action ->
        for {name, person} <- people,
            Ash.can?({Binding, action}, person.actor, tenant: ctx.tenant),
            do: name
      end

      assert allowed.(:use_version) == [:admin, :creator]
      assert allowed.(:use_version) == allowed.(:bind)
      refute Ash.can?({Binding, :use_version}, nil, tenant: ctx.tenant)

      key = key()
      v1 = process!(key, ctx.platform)
      _v2 = process!(key, ctx.platform)
      offered = row(ctx.admin, v1).id

      for person <- [people[:builder], writer] do
        assert %{offered?: false, what_it_does: nil} = row(person, v1)
        assert {:error, _messages} = invoke(person, offered)

        assert {:error, %Ash.Error.Forbidden{}} =
                 Version
                 |> Ash.ActionInput.for_action(:use_version, %{record_id: offered},
                   actor: person.actor,
                   tenant: ctx.tenant
                 )
                 |> Ash.run_action()
      end

      assert bindings(ctx.tenant) == []
      assert {:ok, _messages} = press(creator, v1)
      assert [%{bound_by_id: by}] = bindings(ctx.tenant)
      assert by == creator.user.id
    end

    test "a key whose version in use the reader may not read is left out", ctx do
      key = key()
      own = process!(key, ctx.tenant)
      _baseline = process!(key, ctx.platform)
      assert {:ok, _messages} = press(ctx.admin, own)

      nobody = DailyFixtures.member!(ctx.admin, "Reads nothing", [])
      assert rows(nobody, key) == []
      assert length(rows(ctx.admin, key)) == 2
    end
  end

  describe "the question says" do
    test "what new and running cases do, and that the two kinds differ", ctx do
      key = key()
      v1 = process!(key, ctx.platform)
      process!(key, ctx.platform)
      table = decision!(key, ctx.tenant)

      process = row(ctx.admin, v1).what_it_does

      assert process =~
               "New cases use version 1. Running cases keep their version, but a sub-process " <>
                 "they have not reached starts on the chosen version, unless the diagram names " <>
                 "another for it."

      assert process =~ "This is the platform's version"

      assert process =~
               "a newer version is used only when somebody chooses it here or a release puts it"

      refute process =~ "A later release"

      decision = row(ctx.admin, table, :decision).what_it_does

      assert decision =~
               "New cases use version 1. Running cases also use it at steps they have not " <>
                 "reached, unless a release pinned their version."

      refute decision =~ "the platform's version"

      # Once somebody has chosen, newer versions have already stopped arriving by themselves.
      assert {:ok, _messages} = press(ctx.admin, v1)
      refute Enum.at(rows(ctx.admin, key), 0).what_it_does =~ "From now on"
    end

    test "it in French, and refuses in French", ctx do
      Gettext.put_locale(AshEnterpriseWeb.Gettext, "fr")
      key = key()
      v1 = process!(key, ctx.platform)
      v2 = process!(key, ctx.platform)
      table = decision!(key, ctx.tenant)

      assert row(ctx.admin, v1).what_it_does =~ "Les nouveaux dossiers utilisent la version 1."
      assert row(ctx.admin, table, :decision).what_it_does =~ "sauf si une mise en production"

      assert %{"title" => title} = asked(ctx.admin, v1)
      assert title == "Utiliser la version 1 de la plateforme pour #{key} ?"

      %{id: seen} = row(ctx.admin, v1)
      _v3 = process!(key, ctx.platform)
      assert {:error, messages} = invoke(ctx.admin, seen)
      assert feedback(messages) =~ "a changé depuis que vous avez ouvert cette page"
      assert {:ok, messages} = press(ctx.admin, v2)
      assert feedback(messages) =~ "utilisent la version 2"
    end

    test "which recipes were published for other versions, its sub-processes included", ctx do
      child = key()
      _child_v1 = process!(child, ctx.tenant)
      parent = key()
      process!(parent, ctx.tenant, calling(child))

      direct = recipe!(child, ctx)
      above = recipe!(parent, ctx)
      elsewhere = key()
      process!(elsewhere, ctx.tenant)
      unrelated = recipe!(elsewhere, ctx)

      # Nothing ran under a Binding, so a second version would run at once: hold the first.
      assert [%{version: 1, state: :in_use}] = rows(ctx.admin, child)

      {:ok, _held} =
        Binding.hold_running(Resolver.runs(:process, child, ctx.tenant).id, system(ctx.tenant))

      child_v2 = process!(child, ctx.tenant)

      words = row(ctx.admin, child_v2).what_it_does

      assert words =~
               "The recipes #{Enum.join(Enum.sort([direct, above]), ", ")} were not published for this version"

      refute words =~ unrelated

      assert {:ok, _messages} = press(ctx.admin, child_v2)

      # Going back to the version they were published for stops nothing.
      back = Enum.find(rows(ctx.admin, child), &(&1.version == 1))
      refute back.what_it_does =~ "recipe"
    end

    test "a recipe that leaves every act to a person, where the version has steps that act",
         ctx do
      key = key()
      _v1 = process!(key, ctx.platform)

      recipe = key |> draft_recipe!(ctx.tenant) |> Subscription.publish!(system(ctx.tenant))
      assert recipe.authority == :human_tasks_only

      own = process!(key, ctx.tenant, acting())
      plain = process!(key, ctx.tenant)

      assert row(ctx.admin, own).what_it_does =~
               "The recipe #{recipe.key} was not published for this version"

      refute row(ctx.admin, plain).what_it_does =~ "recipe"
    end

    test "which release it replaces, and which cases keep the decision a release pinned", ctx do
      {process, decision} = {key(), key()}
      process!(process, ctx.platform)
      table_v1 = decision!(decision, ctx.platform, "routine")

      release =
        Releases.release!(ctx.clinic, "versions.release", [
          %{kind: "process", key: process},
          %{kind: "decision", key: decision}
        ])

      process_v2 = process!(process, ctx.platform)
      table_v2 = decision!(decision, ctx.platform, "urgent")

      assert row(ctx.admin, process_v2).what_it_does =~
               "This replaces version 1, which the release versions.release put in use."

      assert row(ctx.admin, table_v2, :decision).what_it_does =~
               "The release versions.release pins version 1: cases of the processes it covers " <>
                 "keep using that one, new cases included"

      assert row(ctx.admin, process_v2).what_it_does =~
               "One that no longer names this process removes it: new cases then use the " <>
                 "platform's newest version"

      assert row(ctx.admin, table_v2, :decision).what_it_does =~
               "One that no longer names this decision removes it"

      assert {:ok, _messages} = press(ctx.admin, process_v2)
      assert {:ok, _messages} = press(ctx.admin, table_v2, :decision)

      # Somebody has chosen since, so the next choice replaces theirs and not the release's.
      process_v3 = process!(process, ctx.platform)
      refute row(ctx.admin, process_v3).what_it_does =~ "versions.release"

      # The words are what happens: the new case runs the chosen process, and decides with the
      # table the release pinned. A case under no release decides with the chosen one.
      instance = start!(process, ctx)
      assert instance.definition_id == process_v2.id
      assert instance.release_manifest_id == release.id
      assert decided(decision, instance, ctx.tenant) == {"routine", table_v1.version}
      assert decided(decision, nil, ctx.tenant) == {"urgent", table_v2.version}
    end
  end

  describe "what predicts a start" do
    test "a recipe is checked against, and granted, the version an event would start", ctx do
      key = key()
      held = process!(key, ctx.tenant)
      _baseline = process!(key, ctx.platform)
      assert {:ok, _messages} = press(ctx.admin, held)
      _newer = process!(key, ctx.tenant, acting())

      # The latest published acts on its own; the one in use does not.
      recipe = key |> draft_recipe!(ctx.tenant) |> Subscription.publish!(system(ctx.tenant))
      assert recipe.status == :published

      granted = recipe!(key, ctx)
      assert granted_ids(granted, ctx.tenant) == [held.id]
    end

    test "a recipe over a baseline the organization never copied is checked against it", ctx do
      key = key()
      process!(key, ctx.platform, acting())

      assert {:error, error} =
               key |> draft_recipe!(ctx.tenant) |> Subscription.publish(system(ctx.tenant))

      assert Exception.message(error) =~ "has steps that act on their own"
    end
  end

  ## Reading and pressing, as the page does

  defp opts(person), do: [actor: person.actor, tenant: person.tenant]
  defp system(tenant), do: [actor: SystemActor.process(), tenant: tenant]
  defp key, do: "versions.k#{System.unique_integer([:positive])}"

  defp rows(person, key) do
    Version
    |> Ash.Query.for_read(:read, %{}, opts(person))
    |> Ash.Query.filter(key == ^key)
    |> Ash.Query.sort(:position)
    |> Ash.Query.load(:what_it_does)
    |> Ash.read!()
  end

  defp row(person, %{id: id, key: key}, kind \\ :process),
    do: Enum.find(rows(person, key), &(&1.definition_id == id and &1.kind == kind))

  defp press(person, definition, kind \\ :process),
    do: invoke(person, row(person, definition, kind).id)

  defp invoke(person, id) do
    message =
      AshEnterprise.A2uiMessage.ash_action(VersionsUI, "invoke", %{
        "action" => "use_version",
        "component" => "table",
        "recordId" => id
      })

    AshA2ui.ActionHandler.handle(VersionsUI, message, opts(person) ++ locale())
  end

  # What the page's dialog asks about a version.
  defp asked(person, %{id: id, key: key}) do
    options =
      opts(person) ++ locale() ++ [query_state: %{"search" => key, "page" => 1}]

    %{"updateDataModel" => %{"value" => %{"records" => records}}} =
      AshA2ui.Info.build_data_model(VersionsUI, options)

    Enum.find(records, &(&1["id"] =~ id))["_ask_use_version"]
  end

  defp locale, do: AshEnterpriseWeb.Locale.a2ui_opts(Gettext.get_locale(AshEnterpriseWeb.Gettext))

  defp feedback(messages),
    do:
      messages |> Enum.map_join("\n", &inspect(&1, limit: :infinity, printable_limit: :infinity))

  ## What there is to choose from

  defp process!(key, tenant, xml \\ bpmn()) do
    definition = Definition.create!(%{key: key, name: key, xml: xml}, system(tenant))
    assert definition.errors in [nil, []]
    Definition.publish!(definition, system(tenant))
  end

  defp decision!(key, tenant, route \\ "routine") do
    definition = Decision.create!(%{key: key, name: key, xml: dmn(route)}, system(tenant))
    assert definition.errors in [nil, []]
    Decision.publish!(definition, system(tenant))
  end

  defp bindings(tenant) do
    Binding
    |> Ash.Query.for_read(:read, %{}, system(tenant))
    |> Ash.Query.filter(contains(key, "versions.k"))
    |> Ash.read!()
  end

  defp events(%{id: id}, tenant) do
    EventLog
    |> Ash.Query.for_read(:read, %{}, system(tenant))
    |> Ash.Query.filter(resource == ^Binding and record_id == ^id)
    |> Ash.read!()
  end

  # A start by key, which asks the same loader an event's start does.
  defp start!(key, ctx) do
    AshBpmn.start_instance!(AshEnterprise.Bpmn,
      execution_context: :live,
      process: key,
      subject: ctx.admin.user,
      actor: ctx.admin.actor,
      tenant: ctx.tenant
    )
  end

  defp decided(key, instance, tenant) do
    {:ok, result} =
      AshEnterprise.Process.DecisionResolver.decide(key, %{"tier" => "standard"}, %{
        tenant: tenant,
        instance: instance
      })

    {result.outputs["Route"], result.version}
  end

  defp draft_recipe!(process_key, tenant) do
    Subscription.create!(
      %{
        key: "versions.recipe.#{System.unique_integer([:positive])}",
        match_resource: inspect(Credential),
        match_action: :record,
        match_action_type: :create,
        process_key: process_key
      },
      system(tenant)
    )
  end

  # A recipe its publisher granted, for the version that ran when they published it.
  defp recipe!(process_key, ctx) do
    process_key
    |> draft_recipe!(ctx.tenant)
    |> Subscription.publish_granted!(actor: ctx.admin.actor, tenant: ctx.tenant)
    |> Map.fetch!(:key)
  end

  defp granted_ids(recipe_key, tenant) do
    Subscription
    |> Ash.Query.filter(key == ^recipe_key)
    |> Ash.read_one!(system(tenant))
    |> Map.fetch!(:granted_definition_ids)
  end

  defp bpmn, do: document("", ~s(<bpmn2:sequenceFlow id="F" sourceRef="S" targetRef="E"/>))

  defp calling(child), do: with_step("callActivity", ~s(<ash:process key="#{child}"/>))
  defp acting, do: with_step("serviceTask", ~s(<ash:taskConfig action="reject_request"/>))

  defp with_step(type, extension) do
    document(
      """
      <bpmn2:#{type} id="Step" name="Step">
        <bpmn2:extensionElements>#{extension}</bpmn2:extensionElements>
        <bpmn2:incoming>F</bpmn2:incoming><bpmn2:outgoing>G</bpmn2:outgoing>
      </bpmn2:#{type}>
      """,
      """
      <bpmn2:sequenceFlow id="F" sourceRef="S" targetRef="Step"/>
      <bpmn2:sequenceFlow id="G" sourceRef="Step" targetRef="E"/>
      """
    )
  end

  defp document(steps, flows) do
    incoming = if steps == "", do: "F", else: "G"

    """
    <?xml version="1.0" encoding="UTF-8"?>
    <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL"
                       xmlns:ash="https://github.com/lukegalea/ash_bpmn/ns">
      <bpmn2:process id="P" isExecutable="true">
        <bpmn2:startEvent id="S"><bpmn2:outgoing>F</bpmn2:outgoing></bpmn2:startEvent>
        #{steps}
        <bpmn2:endEvent id="E"><bpmn2:incoming>#{incoming}</bpmn2:incoming></bpmn2:endEvent>
        #{flows}
      </bpmn2:process>
    </bpmn2:definitions>
    """
  end

  defp dmn(route) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <definitions xmlns="https://www.omg.org/spec/DMN/20230324/MODEL/"
                 id="route" name="Route" namespace="https://example.com/dmn/route">
      <inputData id="input_tier" name="tier">
        <variable id="var_tier" name="tier" typeRef="string"/>
      </inputData>
      <decision id="decision_route" name="Route">
        <variable id="var_route" name="Route" typeRef="string"/>
        <informationRequirement id="req"><requiredInput href="#input_tier"/></informationRequirement>
        <decisionTable id="table_route" hitPolicy="UNIQUE">
          <input id="clause"><inputExpression id="expr" typeRef="string"><text>tier</text></inputExpression></input>
          <output id="out" name="Route" typeRef="string"/>
          <rule id="rule">
            <inputEntry id="ie"><text>"standard"</text></inputEntry>
            <outputEntry id="oe"><text>"#{route}"</text></outputEntry>
          </rule>
        </decisionTable>
      </decision>
    </definitions>
    """
  end
end
