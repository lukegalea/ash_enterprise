defmodule AshEnterprise.Studio.AdaptersTest do
  @moduledoc """
  The studio's artifact adapters (C1 task 3) over this host's libraries, on synthetic
  data: a surface drafted against the studio allowlist, a decision and a process drafted
  as draft rows of their own definition resources, what each names in the host (refs),
  and one holder per key (`draft_locked`).

  The drafting person is the tenant's Administrator: drafting a decision or a process is
  writing a definition, which takes the privilege to.
  """

  use AshEnterprise.DataCase, async: false

  alias AshEnterprise.Assistant.Composer
  alias AshEnterprise.Studio.{Adapters, Artifact, PublishedSurface, Session}
  alias AshEnterprise.Test.AssistantFixtures, as: F
  alias AshStudio.Adapters.{Decision, Process, Surface}
  alias AshStudio.Drafting

  @envelope %{"max_turns" => 10, "token_budget" => 20_000, "max_artifacts" => 5}

  setup do
    owner = F.tenant!()
    %{owner: owner, session: active!(owner)}
  end

  defp opts(who), do: [actor: who.actor, tenant: who.tenant]

  defp active!(who) do
    session =
      Session
      |> Ash.Changeset.for_create(:open, %{title: "SYNTHETIC studio"}, opts(who))
      |> Ash.create!()

    run!(
      Session,
      :propose_goal_mine,
      %{record_id: session.id, goal: "SYNTHETIC goal", envelope: @envelope},
      who
    )
    |> then(
      &run!(
        Session,
        :approve_goal_mine,
        %{record_id: &1.id, goal_digest: AshStudio.Goal.digest(&1.goal, &1.envelope)},
        who
      )
    )
  end

  defp run!(resource, action, args, who) do
    resource |> Ash.ActionInput.for_action(action, args, opts(who)) |> Ash.run_action!()
  end

  defp adapter!(type) do
    {:ok, adapter} = Adapters.for_type(type)
    adapter
  end

  defp draft(who, session, type, key, content),
    do: Drafting.draft(Artifact, session.id, type, key, content, adapter!(type), opts(who))

  defp dmn(label) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <definitions xmlns="https://www.omg.org/spec/DMN/20230324/MODEL/"
                 xmlns:dmndi="https://www.omg.org/spec/DMN/20230324/DMNDI/"
                 xmlns:dc="http://www.omg.org/spec/DMN/20180521/DC/"
                 id="studio_label_definitions"
                 name="Studio label"
                 namespace="https://ash-enterprise.example/dmn/studio-label"
                 expressionLanguage="https://www.omg.org/spec/DMN/20230324/FEEL/"
                 typeLanguage="https://www.omg.org/spec/DMN/20230324/FEEL/">
      <inputData id="input_tier" name="tier">
        <variable id="var_tier" name="tier" typeRef="string"/>
      </inputData>
      <decision id="decision_label" name="Label">
        <variable id="var_label" name="Label" typeRef="string"/>
        <informationRequirement id="req_label">
          <requiredInput href="#input_tier"/>
        </informationRequirement>
        <decisionTable id="table_label" hitPolicy="UNIQUE">
          <input id="clause_tier">
            <inputExpression id="expr_tier" typeRef="string"><text>tier</text></inputExpression>
          </input>
          <output id="out_label" name="Label" typeRef="string"/>
          <rule id="rule_standard">
            <inputEntry id="ie_standard"><text>"standard"</text></inputEntry>
            <outputEntry id="oe_standard"><text>"#{label}"</text></outputEntry>
          </rule>
        </decisionTable>
      </decision>
      <dmndi:DMNDI>
        <dmndi:DMNDiagram id="diagram_label">
          <dmndi:DMNShape id="shape_label" dmnElementRef="decision_label">
            <dc:Bounds height="80" width="180" x="160" y="80"/>
          </dmndi:DMNShape>
          <dmndi:DMNShape id="shape_tier" dmnElementRef="input_tier">
            <dc:Bounds height="60" width="180" x="160" y="280"/>
          </dmndi:DMNShape>
        </dmndi:DMNDiagram>
      </dmndi:DMNDI>
    </definitions>
    """
  end

  defp bpmn(action) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL"
                       xmlns:ash="https://github.com/lukegalea/ash_bpmn/ns"
                       id="studio_process_definitions">
      <bpmn2:process id="StudioProcess" isExecutable="true">
        <bpmn2:startEvent id="S"><bpmn2:outgoing>F1</bpmn2:outgoing></bpmn2:startEvent>
        <bpmn2:serviceTask id="Notify" name="Notify">
          <bpmn2:extensionElements><ash:taskConfig action="#{action}"/></bpmn2:extensionElements>
          <bpmn2:incoming>F1</bpmn2:incoming>
          <bpmn2:outgoing>F2</bpmn2:outgoing>
        </bpmn2:serviceTask>
        <bpmn2:endEvent id="E"><bpmn2:incoming>F2</bpmn2:incoming></bpmn2:endEvent>
        <bpmn2:sequenceFlow id="F1" sourceRef="S" targetRef="Notify"/>
        <bpmn2:sequenceFlow id="F2" sourceRef="Notify" targetRef="E"/>
      </bpmn2:process>
    </bpmn2:definitions>
    """
  end

  defp model_cache_size do
    prefix = {AshDecisions.Evaluator, :model}
    Enum.count(:persistent_term.get(), &match?({{^prefix, _hash}, _}, &1))
  end

  describe "surfaces" do
    setup do
      {:ok, composed} = Composer.compose(%{show: "tasks", display: "table"})
      %{spec: composed.spec}
    end

    test "draft canonically, with the resources, fields and read actions they name", ctx do
      assert {:ok, artifact} =
               draft(ctx.owner, ctx.session, :surface, "studio.my-tasks", ctx.spec)

      assert artifact.status == :draft
      assert is_nil(artifact.draft_ref)
      assert artifact.spec == AshA2ui.Dynamic.serialize(ctx.spec)
      assert artifact.fingerprint == AshA2ui.Dynamic.fingerprint(ctx.spec)
      assert is_nil(artifact.base_fingerprint)

      task = inspect(AshEnterprise.Canonical.Task)
      assert %{"resource" => task, "field" => "title"} in artifact.refs
      assert Enum.any?(artifact.refs, &match?(%{"resource" => ^task, "action" => _}, &1))
      assert artifact.refs == AshStudio.Artifact.Adapter.normalize_refs(artifact.refs)

      {adapter, adapter_opts} = adapter!(:surface)
      assert {:ok, []} = adapter.validate(artifact, adapter_opts ++ opts(ctx.owner))
      assert {:ok, ["a new surface"]} = adapter.diff(artifact, adapter_opts ++ opts(ctx.owner))
    end

    test "refuse a spec outside the allowlist, or one that acts", ctx do
      assert {:error, [_ | _]} =
               draft(ctx.owner, ctx.session, :surface, "studio.secrets", %{
                 ctx.spec
                 | "resource" => "secrets"
               })

      [component | rest] = ctx.spec["components"]

      acting = %{
        ctx.spec
        | "components" => [Map.put(component, "row_actions", ["complete_mine"]) | rest]
      }

      assert {:error, [_ | _]} = draft(ctx.owner, ctx.session, :surface, "studio.acting", acting)
      assert Ash.read!(Artifact, opts(ctx.owner)) == []
    end

    test "publish the next version of their key; a later draft compares against it", ctx do
      {:ok, artifact} = draft(ctx.owner, ctx.session, :surface, "studio.my-tasks", ctx.spec)
      {adapter, adapter_opts} = adapter!(:surface)
      merge_opts = adapter_opts ++ opts(ctx.owner) ++ [authorize?: false]

      assert {:ok, %PublishedSurface{version: 1} = published} =
               adapter.publish(artifact, %{title: "SYNTHETIC my tasks", audience: []}, merge_opts)

      assert published.fingerprint == artifact.fingerprint

      assert {:ok, %PublishedSurface{version: 2}} =
               adapter.publish(artifact, %{title: "SYNTHETIC my tasks"}, merge_opts)

      {:ok, calendar} = Composer.compose(%{show: "tasks", display: "board"})

      assert {:ok, revised} =
               draft(ctx.owner, ctx.session, :surface, "studio.my-tasks", calendar.spec)

      assert revised.id == artifact.id

      assert {:ok, [_ | _] = summary} = adapter.diff(revised, adapter_opts ++ opts(ctx.owner))
      refute summary == ["a new surface"]

      {:ok, again} = draft(ctx.owner, active!(ctx.owner), :surface, "studio.my-tasks-2", ctx.spec)
      assert is_nil(again.base_fingerprint)
    end
  end

  describe "decisions" do
    test "draft into one library draft, revised in place, with its published base", ctx do
      {adapter, adapter_opts} = adapter!(:decision)
      ao = adapter_opts ++ opts(ctx.owner)

      assert {:ok, first} = draft(ctx.owner, ctx.session, :decision, "studio.label", dmn("one"))
      row = Ash.get!(AshEnterprise.Decisions.Definition, first.draft_ref, opts(ctx.owner))
      assert row.status == :draft
      assert first.fingerprint == "sha256:" <> row.content_hash
      assert is_nil(first.base_fingerprint)
      assert first.refs == []

      assert {:ok, second} = draft(ctx.owner, ctx.session, :decision, "studio.label", dmn("two"))
      assert second.id == first.id
      assert second.draft_ref == first.draft_ref
      refute second.fingerprint == first.fingerprint

      assert {:ok, _warnings} = adapter.validate(second, ao)
      assert {:ok, [_ | _]} = adapter.diff(second, ao)
      assert {:ok, %{outputs: outputs}} = Decision.evaluate(second, %{"tier" => "standard"}, ao)
      assert inspect(outputs) =~ "two"
    end

    test "a document that does not compile is drafted, and validation says why", ctx do
      {adapter, adapter_opts} = adapter!(:decision)

      assert {:ok, broken} =
               draft(
                 ctx.owner,
                 ctx.session,
                 :decision,
                 "studio.broken",
                 String.replace(dmn("x"), "UNIQUE", "RULE ORDER")
               )

      assert {:error, [_ | _]} = adapter.validate(broken, adapter_opts ++ opts(ctx.owner))
    end

    test "evaluating twenty edits of a draft adds nothing to the model cache", ctx do
      {_adapter, adapter_opts} = adapter!(:decision)
      ao = adapter_opts ++ opts(ctx.owner)
      before = model_cache_size()

      for n <- 1..20 do
        {:ok, artifact} =
          draft(ctx.owner, ctx.session, :decision, "studio.cache", dmn("edit #{n}"))

        assert {:ok, %{outputs: outputs}} =
                 Decision.evaluate(artifact, %{"tier" => "standard"}, ao)

        assert inspect(outputs) =~ "edit #{n}"
      end

      assert model_cache_size() == before

      # The measurement can see growth: the evaluator's own path, with the hash, caches.
      {:ok, artifact} = draft(ctx.owner, ctx.session, :decision, "studio.cache", dmn("cached"))
      row = Ash.get!(AshEnterprise.Decisions.Definition, artifact.draft_ref, opts(ctx.owner))
      assert {:ok, _} = AshDecisions.Trial.run(row, %{"tier" => "standard"})
      assert model_cache_size() == before + 1
      AshDecisions.Evaluator.flush_cache(row)
    end
  end

  describe "processes" do
    test "draft, validate and name the actions their tasks call", ctx do
      {adapter, adapter_opts} = adapter!(:process)
      ao = adapter_opts ++ opts(ctx.owner)

      assert {:ok, artifact} =
               draft(ctx.owner, ctx.session, :process, "studio.notify", bpmn("check_licence_expiry"))

      assert {:ok, _warnings} = adapter.validate(artifact, ao)
      assert artifact.refs == [%{"action" => "check_licence_expiry"}]
      assert {:ok, [_ | _]} = adapter.diff(artifact, ao)

      assert Process.refs(%{
               "nodes" => %{
                 "Route" => %{
                   "type" => "businessRuleTask",
                   "decision" => %{"ref" => "studio.label"}
                 },
                 "Call" => %{
                   "type" => "serviceTask",
                   "call" => %{"ref" => "Canonical.Task.capture"}
                 }
               }
             }) == [%{"action" => "Canonical.Task.capture"}, %{"decision" => "studio.label"}]
    end
  end

  describe "one holder per key" do
    setup ctx do
      colleague = F.colleague!(ctx.owner, admin?: true)
      %{colleague: colleague, other_session: active!(colleague)}
    end

    test "a second session is refused the key, named the session that holds it", ctx do
      {:ok, held} = draft(ctx.owner, ctx.session, :decision, "studio.held", dmn("mine"))

      assert {:error, {:draft_locked, %{session_id: holder}}} =
               draft(ctx.colleague, ctx.other_session, :decision, "studio.held", dmn("theirs"))

      assert holder == ctx.session.id

      # The database says the same, whoever asks it directly.
      assert {:error, %Ash.Error.Invalid{}} =
               Artifact
               |> Ash.Changeset.for_create(
                 :draft,
                 %{
                   session_id: ctx.other_session.id,
                   type: :decision,
                   key: "studio.held",
                   fingerprint: held.fingerprint
                 },
                 opts(ctx.colleague)
               )
               |> Ash.create()

      # Discarded, the key is free; the library draft it left is a designer's now.
      run!(Artifact, :discard_mine, %{record_id: held.id}, ctx.owner)

      assert {:error, {:draft_locked, :designer}} =
               draft(ctx.colleague, ctx.other_session, :decision, "studio.held", dmn("theirs"))

      AshEnterprise.Decisions.Definition
      |> Ash.get!(held.draft_ref, opts(ctx.owner))
      |> Ash.Changeset.for_destroy(:discard, %{}, opts(ctx.owner))
      |> Ash.destroy!()

      assert {:ok, %Artifact{session_id: session_id}} =
               draft(ctx.colleague, ctx.other_session, :decision, "studio.held", dmn("theirs"))

      assert session_id == ctx.other_session.id
    end

    test "a surface key is held the same way", ctx do
      {:ok, composed} = Composer.compose(%{show: "tasks", display: "table"})
      {:ok, _} = draft(ctx.owner, ctx.session, :surface, "studio.board", composed.spec)

      assert {:error, {:draft_locked, %{session_id: holder}}} =
               draft(ctx.colleague, ctx.other_session, :surface, "studio.board", composed.spec)

      assert holder == ctx.session.id
    end
  end

  describe "a host without the library" do
    defmodule Missing do
      @behaviour AshStudio.Artifact.Adapter
      def type, do: :surface
      def library, do: AshStudio.NoSuchLibrary
      def draft(_, _, _), do: AshStudio.Artifact.Adapter.ensure!(__MODULE__)
      def validate(_, _), do: {:ok, []}
      def diff(_, _), do: {:ok, []}
      def fingerprint(_), do: ""
      def publish(_, _, _), do: {:ok, nil}
      def refs(_), do: []
    end

    test "is told which library an adapter needs" do
      refute AshStudio.Artifact.Adapter.available?(Missing)
      assert AshStudio.Artifact.Adapter.available?(Surface)
      assert AshStudio.Artifact.Adapter.available?(Process)

      assert_raise AshStudio.Artifact.Adapter.MissingLibrary, ~r/AshStudio.NoSuchLibrary/, fn ->
        Missing.draft(nil, nil, [])
      end
    end

    test "agent versions have no adapter yet" do
      assert {:error, _} = Adapters.for_type(:agent_version)
    end
  end
end
