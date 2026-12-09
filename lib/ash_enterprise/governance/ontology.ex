defmodule AshEnterprise.Governance.Ontology do
  @moduledoc """
  The generated ontology overlay (`docs/ontology.json`, format
  `ash_enterprise.ontology/1`): one entry per inventoried resource saying what
  kind of backing it has, where its rows live, which actions it offers, what
  those actions do and how it links ([ADR 0081](../../../docs/adr/0081-the-ontology-view-is-derived.md)).

  ## What it is built from

  The resource list is the data inventory's (`DataInventory.resources/0`), so
  the two files describe the same build. Relationships are read from the
  semantic manifest (`AshAgentTools.semantic_manifest/1`); actions from the
  resource's own action declarations, which the manifest's action symbols also
  describe. A backing
  facet and its hop chain are read from declarations: `ash_strangler`'s
  facade, strangler, union and derived declarations
  (`AshStrangler.Facade.Hop.chain/1`, `AshStrangler.Union.Info`,
  `AshStrangler.Derived.Info`), and, for the kinds no package declares yet,
  the host lists in `BackingDeclarations` — `projected` and `folded`. A
  resource with no other declaration is `owned`.

  ## What each action carries

  Beyond `name`, `action_type` and `primary`, an action carries its effects,
  posture, consequence and edges, each read from a declaration:

    * `effects` — the writes the action declares: the built-in change targets
      (`set_attribute`, `atomic_update`, `relate_actor`, cascades, …) and every
      `manage_relationship` target with its management type. A custom change
      module's writes are not declared in a form the overlay can read, so they
      are not projected.
    * `posture` — the approval posture of the action's `effects` declaration
      (`AshAgent.Effects`), where one exists.
    * `consequence` — what running it does: `read`, `mutation` or
      `destructive`, from the declaration when there is one and from the
      action's type otherwise, the way `AshEnterprise.Canvas.Registry`
      derives it.
    * `emits` — the signals the action declares (`emit`), as
      `Module.signal`.
    * `listens` — the signals a `signals_in` listener runs this action for.
    * `oban` — the AshOban triggers and scheduled actions that run this
      action.
    * `bpmn` and `recipes` — the recipe packs under `priv/packs/` that start a
      process on this action: the process keys (`bpmn`) and the recipe keys
      (`recipes`). A baseline process under `priv/bpmn/` binds no resource in
      a declaration, so it produces no edge; the packs are the declarative
      source.

  Every edge field is omitted when it is empty, so an action with no edges
  adds no keys.

  ## Which manifest it is keyed by

  The manifest scans every module the application has compiled, and under
  `MIX_ENV=test` that includes modules defined under `test/` (the agent-spike
  resources among them). The overlay describes the inventoried resources, so
  it keeps only the manifest symbols whose module is inventoried, and
  `manifest_digest` is the digest of that view — the manifest without its own
  hash, carrying the inventoried symbols. Two builds of the same `lib/` code
  therefore record the same digest in every environment, and the digest still
  moves when any symbol the overlay was built from moves.

  ## What it never contains

  The overlay describes the code, not a deployment and not a toolchain. A
  hop's `relation` is `%{repo, schema, table}` as declared
  (`AshStrangler.Facade.Hop.relation/1`); the package's `dataset` is
  deliberately not read, because it carries the repo's host, port and
  database, and the hop's `mapping_version` is not projected either, because
  it is a hash over the compiled DSL state and so varies with the compiler
  that built the resource. Two builds of the same code therefore produce the
  same file on every machine, and a test asserts that no entry carries a
  host, port or database key.

  ## Determinism

  Resources are sorted by module, actions and relationships by name, and hops
  keep the chain's order. `GeneratedJSON.digest/1` of the body (without the
  `digest` key) is the file's top-level `digest`; `manifest_digest` is the
  digest of the inventoried manifest view. Both are stable across builds and
  environments, and `mix ash_enterprise.ontology.overlay --check` fails when
  the committed file is not what the declarations render now.

  ## Sections the generator maps

  `section_map/0` says, for every Spark section the inventoried resources
  use, which part of the overlay carries that section's information, or why
  the overlay does not carry it. A test fails when a resource uses a section
  the map does not name, so a new extension cannot add a declaration the
  overlay silently ignores.
  """

  alias AshEnterprise.Governance.{BackingDeclarations, DataInventory, GeneratedJSON}

  @format "ash_enterprise.ontology/1"
  @task "mix ash_enterprise.ontology.overlay"

  @key_order ~w(format note generator manifest_digest digest resources module domain kind phase
                relation hops actions relationships name action_type primary
                effects posture consequence emits listens oban bpmn recipes manage
                attributes type destination resource source repo schema table)

  @doc "The file's format tag."
  @spec format() :: String.t()
  def format, do: @format

  @doc "The command that regenerates the file."
  @spec task() :: String.t()
  def task, do: @task

  @doc "The full overlay document: the body plus its digest."
  @spec build() :: map()
  def build do
    manifest = manifest()
    symbols = kept_symbols(manifest)
    by_module = Enum.group_by(symbols, &module_of/1)
    pack_edges = pack_edges_by_action()

    body = %{
      "format" => @format,
      "note" =>
        "Generated from the compiled declarations by `#{@task}`; do not edit. " <>
          "It describes the code, names no deployment and attests nothing about a running system.",
      "generator" => %{"name" => "ash_enterprise", "version" => generator_version()},
      "manifest_digest" => manifest_digest(manifest, symbols),
      "resources" =>
        DataInventory.resources()
        |> Enum.map(&entry(&1, Map.get(by_module, name(&1), []), pack_edges))
        |> Enum.sort_by(& &1["module"])
    }

    Map.put(body, "digest", GeneratedJSON.digest(body))
  end

  # The manifest covers every module the otp_app has compiled, and under
  # MIX_ENV=test that includes modules defined under `test/`. The overlay
  # describes the inventoried resources only, so it keeps only their symbols
  # — and `manifest_digest` attests that view, not the whole manifest, so the
  # file does not depend on which environment rendered it.
  defp kept_symbols(manifest) do
    inventoried = MapSet.new(DataInventory.resources(), &name/1)

    Enum.filter(manifest["symbols"], &MapSet.member?(inventoried, module_of(&1)))
  end

  defp manifest_digest(manifest, symbols) do
    manifest
    |> Map.delete("hashes")
    |> Map.put("symbols", symbols)
    |> GeneratedJSON.digest()
  end

  @doc """
  Encodes a document with the overlay's key order, so the committed file is
  byte-stable.
  """
  @spec encode(map()) :: String.t()
  def encode(document), do: GeneratedJSON.encode(document, @key_order)

  @doc """
  The backing kind of `resource`, in ADR 0081's precedence: `facade`,
  `strangled`, `union`, `derived`, `projected`, `folded`, `owned`. Each kind
  is read from a declaration; a resource none of them declares is `owned`.
  """
  @spec kind(module()) :: String.t()
  def kind(resource) do
    cond do
      facade?(resource) -> "facade"
      AshStrangler.Info.strangled?(resource) -> "strangled"
      AshStrangler.Migration.union?(resource) -> "union"
      AshStrangler.Migration.derived?(resource) -> "derived"
      BackingDeclarations.projected(resource) -> "projected"
      BackingDeclarations.folded(resource) -> "folded"
      true -> "owned"
    end
  end

  @doc """
  Where each Spark section's information lives in the overlay, or why the
  overlay does not carry it. Keyed by `Extension.section`; the core Ash
  sections are keyed by `Ash.Resource.Dsl.section`. The test that holds this
  map against the resources fails on a section the map does not name.
  """
  @spec section_map() :: %{String.t() => String.t()}
  def section_map do
    %{
      # Core Ash sections.
      "Ash.Resource.Dsl.attributes" =>
        "the entry's relation (the resource's own table or view) and the accept of each action",
      "Ash.Resource.Dsl.actions" => "actions, with effects, posture, consequence and edges",
      "Ash.Resource.Dsl.relationships" => "relationships",
      "Ash.Resource.Dsl.changes" =>
        "actions[].effects, for the built-in changes whose target is declarable",
      "Ash.Resource.Dsl.resource" =>
        "not projected: the primary key and identities are ADR 0081 decision 7's pinned digests, not this overlay",
      "Ash.Resource.Dsl.identities" =>
        "not projected: identity inputs are decision 7's pinned digests",
      "Ash.Resource.Dsl.aggregates" => "not projected: derived data, not backing or behaviour",
      "Ash.Resource.Dsl.calculations" => "not projected: derived data, not backing or behaviour",
      "Ash.Resource.Dsl.code_interface" =>
        "not projected: a naming over actions the overlay already lists",
      "Ash.Resource.Dsl.preparations" =>
        "not projected: read shaping; an action's steps are in its manifest symbol",
      "Ash.Resource.Dsl.validations" => "not projected: a check, not a write or an edge",
      "Ash.Resource.Dsl.pipelines" =>
        "not projected: a write pipeline's steps are behaviour, not a declared effect target",
      "Ash.Resource.Dsl.signals_in" =>
        "actions[].listens, for the listeners the section declares",
      "Ash.Resource.Dsl.multitenancy" => "not projected: a scoping rule, not backing",
      "Ash.Resource.Dsl.temporal" =>
        "not projected: a read/write discipline over versions, not a second backing",
      # Extensions, host and package.
      "Ash.Notifier.PubSub.pub_sub" =>
        "not projected: delivery of notifications, not an edge in the model",
      "Ash.Policy.Authorizer.policies" => "not projected: the manifest carries policies",
      "Ash.Policy.Authorizer.field_policies" =>
        "not projected: field-level authorization, same reason as policies",
      "AshPostgres.DataLayer.postgres" => "the entry's relation and every hop's relation parts",
      "AshAdmin.Resource.admin" => "not projected: a surface, not the model",
      "AshAgent.Approval.Dsl.approval_posture" =>
        "actions[].posture where the posture floor applies",
      "AshAgent.Effects.effects" =>
        "actions[].posture and actions[].consequence where the declaration decides",
      "AshAgent.Invocation.Dsl.invocation" =>
        "not projected: governed invocation wiring, not backing or an edge",
      "AshAgent.Mission.Dsl.mission" => "not projected: agent mission text, not the model",
      "AshAgent.Run.Dsl.run" => "not projected: agent run wiring, not backing or an edge",
      "AshAi.mcp_resources" => "not projected: a surface over actions the overlay already lists",
      "AshAi.tools" => "not projected: a surface over actions the overlay already lists",
      "AshAi.vectorize" => "not projected: an index over attributes, not backing",
      "AshArchival.Resource.archive" =>
        "not projected: a write behaviour of existing actions, not a declared effect target",
      "AshAuthentication.TokenResource.token" =>
        "not projected: the resource's own actions and relation carry what a token store is",
      "AshAuthentication.UserIdentity.user_identity" => "not projected: same",
      "AshAuthentication.authentication" =>
        "not projected: the section's actions are listed like any other action",
      "AshCloak.cloak" => "not projected: encryption of attributes, not backing",
      "AshEnterprise.Integration.Nango.Operations.nango" =>
        "not projected: outbound HTTP operations, described by ash_operations' own manifest",
      "AshEnterprise.SystemOne.JudgedFields.judged_fields" =>
        "not projected: judgment wiring over attributes, not backing",
      "AshEvents.EventLog.event_log" =>
        "not projected: the log's own resources are inventoried entries",
      "AshEvents.EventLog.replay_overrides" => "not projected: replay behaviour, not backing",
      "AshEvents.Events.events" =>
        "not projected: event recording of existing actions, not a declared effect target",
      "AshEvents.Events.seeder" => "not projected: seeding, not backing",
      "AshEvents.Projections.ProjectionResource.projection_resource" =>
        "the projected facet, once a projection declares it and the host list moves to it",
      "AshGraphql.Resource.graphql" =>
        "not projected: a surface over actions the overlay already lists",
      "AshGreenmask.Resource.greenmask" =>
        "not projected: pseudoanonymization, derived from the declarations the overlay already reflects",
      "AshJsonApi.Resource.json_api" =>
        "not projected: a surface over actions the overlay already lists",
      "AshJudgments.Registry.judgments" => "not projected: judgment declarations, not backing",
      "AshOban.oban" => "actions[].oban, for the triggers and scheduled actions the section runs",
      "AshOpenLineage.Extension.lineage" =>
        "not projected: the facet and relation this overlay already carries are the lineage input",
      "AshOperations.operations" =>
        "not projected: declared HTTP operations, described by ash_operations' own manifest",
      "AshPlatform.SystemAttributes.platform" =>
        "not projected: attribute composition, visible through the relation and accepts",
      "AshSignatures.Member.Dsl.signatures" => "not projected: signature membership, not backing",
      "AshSignatures.Request.Dsl.signature_request" =>
        "not projected: signature requests, not backing",
      "AshStateMachine.state_machine" =>
        "not projected: a state attribute and transitions, not backing",
      "AshStrangler.Resource.strangler" =>
        "the strangled kind, its phase and its hop chain with relation parts",
      "AshStrangler.Facade.facade" => "the facade kind and its hop chain",
      "AshStrangler.Union.Dsl.union" =>
        "the union kind and one hop per legacy branch, without column lineage",
      "AshStrangler.Derived.Dsl.derived" =>
        "the derived kind and its twin hop, without column lineage",
      "AshStrangler.Twin.twin" =>
        "not projected: the twin is a hop's resource, named where the chain names it"
    }
  end

  defp entry(resource, symbols, pack_edges) do
    unless Enum.any?(symbols, &(&1["kind"] == "resource")) do
      raise ArgumentError,
            "#{inspect(resource)} has no resource symbol in the semantic manifest, " <>
              "so its overlay entry would be incomplete"
    end

    kind = kind(resource)

    %{
      "module" => name(resource),
      "domain" => domain(resource, symbols),
      "kind" => kind,
      "phase" => phase(resource, kind),
      "relation" => relation(resource),
      "hops" => hops(resource, kind),
      "actions" => actions(resource, pack_edges),
      "relationships" => relationships(symbols)
    }
  end

  defp domain(resource, symbols) do
    symbols
    |> Enum.find(&(&1["kind"] == "resource"))
    |> Map.get("domain")
    |> case do
      nil -> resource |> Ash.Resource.Info.domain() |> inspect_or_nil()
      domain when is_binary(domain) -> domain
    end
  end

  # The strangler phase of a strangled resource: the single control knob the
  # `strangler` section declares (ADR 0081's facet table, "with the strangler
  # phase").
  defp phase(resource, "strangled") do
    resource_phase = Spark.Dsl.Extension.get_opt(resource, [:strangler], :phase)
    resource_phase && Atom.to_string(resource_phase)
  end

  defp phase(_resource, _kind), do: nil

  # A facade and a strangled resource name a hop chain: the facade has no
  # storage, and the strangled resource's rows live in its twin's relation.
  # A union names one hop per legacy branch and a derived resource names its
  # twin, both as relation parts and without column lineage — ash_strangler
  # does not emit lineage for them yet, and the naming rule stays P4a-L3
  # (ONT-118, amendment D3). A projected or folded resource names the recorded
  # source its rows come from. A hop's `relation` is read from declarations
  # only; its `dataset` would carry the repo's host, port and database and is
  # never touched.
  defp hops(resource, kind)

  defp hops(resource, kind) when kind in ["facade", "strangled"] do
    case AshStrangler.Facade.Hop.chain(resource) do
      {:error, reason} ->
        raise ArgumentError,
              "cannot read the hop chain of #{inspect(resource)}: #{inspect(reason)}"

      hops when is_list(hops) ->
        Enum.map(hops, &hop/1)
    end
  end

  defp hops(resource, "union") do
    for branch <- AshStrangler.Union.Info.branches(resource) do
      %{
        "kind" => "legacy",
        "resource" => inspect(branch.twin),
        "phase" => branch.phase && Atom.to_string(branch.phase),
        "relation" => relation_parts(branch.twin)
      }
    end
  end

  defp hops(resource, "derived") do
    twin = AshStrangler.Derived.Info.twin(resource)

    [
      %{
        "kind" => "derived",
        "resource" => inspect(twin),
        "relation" => relation_parts(twin)
      }
    ]
  end

  defp hops(_resource, "projected") do
    [
      %{
        "kind" => "projected",
        "resource" => inspect(AshEnterprise.Ingestion.SourceObject),
        "relation" => relation_parts(AshEnterprise.Ingestion.SourceObject)
      }
    ]
  end

  defp hops(_resource, "folded") do
    declaration = BackingDeclarations.folded(AshEnterprise.Canonical.Person)

    [
      %{
        "kind" => "folded",
        "resource" => inspect(declaration.source),
        "relation" => relation_parts(declaration.source),
        "attributes" => declaration.attributes |> Enum.map(&to_string/1) |> Enum.sort()
      }
    ]
  end

  defp hops(_resource, _kind), do: []

  defp hop(%AshStrangler.Facade.Hop{} = hop) do
    %{
      "kind" => Atom.to_string(hop.kind),
      "resource" => inspect(hop.resource),
      "source" => inspect_or_nil(hop.source),
      "relation" => relation_map(hop.relation)
    }
  end

  # `mapping_version` is deliberately not projected. It is a sha256 over
  # `:erlang.term_to_binary/2` of the COMPILED DSL state (ash_strangler's
  # MappingVersion), so it describes the toolchain that built the resource,
  # not the declaration: the same source renders a different hash on a
  # different compiler build, which would make a committed model map
  # disagree across machines. The overlay attests declarations only, and a
  # consumer that needs the live mapping version reads it from the package.

  # The resource's own declared relation: the table it owns, the view a
  # strangled/union/derived resource is. `nil` over storage that is not
  # Postgres (an embedded, in-memory or simple resource, facades among them).
  defp relation(resource) do
    case AshStrangler.Facade.Hop.relation(resource) do
      {:error, reason} ->
        raise ArgumentError,
              "cannot read the relation of #{inspect(resource)}: #{inspect(reason)}"

      nil ->
        nil

      {:ok, relation} ->
        relation_map(relation)
    end
  end

  defp relation_map(nil), do: nil

  defp relation_map(%{repo: repo, schema: schema, table: table}) do
    %{"repo" => inspect(repo), "schema" => schema, "table" => table}
  end

  # The relation parts of any Postgres-backed module, for hops whose source is
  # not the resource itself (a union branch's twin, a fold's assertion
  # source). `nil` over anything else.
  defp relation_parts(module) do
    if Code.ensure_loaded?(module) and
         Ash.Resource.Info.data_layer(module) == AshPostgres.DataLayer do
      %{
        "repo" => inspect(AshPostgres.DataLayer.Info.repo(module)),
        "schema" => AshPostgres.DataLayer.Info.schema(module) || "public",
        "table" => AshPostgres.DataLayer.Info.table(module)
      }
    else
      nil
    end
  end

  # Actions are read from the resource's own declarations, so the same struct
  # carries the manifest's name, type and primary flag and the effects,
  # posture, consequence and edges. Empty edge keys are omitted. Public so a
  # surface or a test can read one resource's action entries without the
  # whole build.
  @doc "The overlay's action entries for `resource`, each with its effects, posture, consequence and edges."
  @spec actions(module(), [map()]) :: [map()]
  def actions(resource, pack_edges \\ pack_edges_by_action()) do
    listeners = listeners_by_action(resource)
    oban_edges = oban_edges_by_action(resource)

    resource
    |> Ash.Resource.Info.actions()
    |> Enum.map(fn action ->
      effect = effects_declaration(resource, action)

      %{
        "name" => Atom.to_string(action.name),
        "action_type" => Atom.to_string(action.type),
        "primary" => Map.get(action, :primary?, false)
      }
      |> put_effects(action)
      |> put_posture(effect)
      |> put_consequence(effect, action)
      |> put_emits(action)
      |> put_field("listens", Map.get(listeners, action.name))
      |> put_field("oban", Map.get(oban_edges, action.name))
      |> put_pack_edges(pack_edges, resource, action)
    end)
    |> Enum.sort_by(&{&1["name"], &1["action_type"]})
  end

  # The writes the action declares, from the built-in changes whose target is
  # declarable: attribute writes (set, atomic, increment, optimistic lock,
  # update_change), actor and cascade relations, and every managed
  # relationship with its management type. A custom change module's writes are
  # not declared in a form the overlay can read and are not projected.
  @attribute_write_ops %{
    Ash.Resource.Change.SetAttribute => :attribute_write,
    Ash.Resource.Change.Atomic => :atomic_update,
    Ash.Resource.Change.AtomicSet => :atomic_set,
    Ash.Resource.Change.Increment => :increment,
    Ash.Resource.Change.OptimisticLock => :optimistic_lock,
    Ash.Resource.Change.UpdateChange => :update_change
  }

  @relationship_write_ops %{
    Ash.Resource.Change.RelateActor => :relate_actor,
    Ash.Resource.Change.CascadeDestroy => :cascade_destroy,
    Ash.Resource.Change.CascadeUpdate => :cascade_update
  }

  defp put_effects(entry, action) do
    effects =
      action
      |> Map.get(:changes, [])
      |> Enum.flat_map(&effect_of/1)
      |> Enum.uniq()
      |> Enum.sort_by(&{&1["op"], &1["target"]})

    put_field(entry, "effects", effects)
  end

  defp effect_of(change) do
    case change && Map.get(change, :change) do
      {Ash.Resource.Change.ManageRelationship, opts} ->
        entry = %{"op" => "manage_relationship", "target" => Atom.to_string(opts[:relationship])}
        manage = opts[:opts][:type]

        if manage do
          Map.put(entry, "manage", Atom.to_string(manage))
        else
          entry
        end

      {module, opts} when is_map_key(@attribute_write_ops, module) and is_list(opts) ->
        [
          %{
            "op" => Atom.to_string(@attribute_write_ops[module]),
            "target" => atom(opts[:attribute])
          }
        ]

      {module, opts} when is_map_key(@relationship_write_ops, module) and is_list(opts) ->
        [
          %{
            "op" => Atom.to_string(@relationship_write_ops[module]),
            "target" => atom(opts[:relationship])
          }
        ]

      _ ->
        []
    end
  end

  defp atom(nil), do: ""
  defp atom(value) when is_atom(value), do: Atom.to_string(value)

  defp effects_declaration(resource, action) do
    if Code.ensure_loaded?(AshAgent.Effects.Info) do
      AshAgent.Effects.Info.effect(resource, action.name)
    else
      nil
    end
  end

  # The approval posture the action's `effects` declaration states; `nil` for
  # an action with no declaration.
  defp put_posture(entry, nil), do: entry

  defp put_posture(entry, effect) do
    posture = %{"approval" => Atom.to_string(effect.approval)}

    posture =
      if effect.approver_role do
        Map.put(posture, "approver_role", Atom.to_string(effect.approver_role))
      else
        posture
      end

    posture =
      if effect.posture_floor? do
        Map.put(posture, "posture_floor", true)
      else
        posture
      end

    Map.put(entry, "posture", posture)
  end

  # What running the action does: the declaration's answer when there is one
  # (the same derivation `AshEnterprise.Canvas.Registry.consequence/3` makes),
  # otherwise the action type's default, and `nil` for a generic action with
  # neither.
  defp put_consequence(entry, %{read_only?: true}, _action),
    do: Map.put(entry, "consequence", "read")

  defp put_consequence(entry, %{destructive?: true}, _action),
    do: Map.put(entry, "consequence", "destructive")

  defp put_consequence(entry, %{}, _action), do: Map.put(entry, "consequence", "mutation")

  defp put_consequence(entry, nil, action) do
    case action.type do
      type when type in [:read, :destroy, :create, :update] ->
        Map.put(entry, "consequence", type |> consequence_of() |> Atom.to_string())

      _ ->
        entry
    end
  end

  defp consequence_of(:read), do: :read
  defp consequence_of(:destroy), do: :destructive
  defp consequence_of(_), do: :mutation

  defp put_emits(entry, action) do
    emits =
      action
      |> Map.get(:emits, [])
      |> Enum.map(&"#{inspect(&1.signal_module)}.#{&1.signal}")
      |> Enum.uniq()
      |> Enum.sort()

    put_field(entry, "emits", emits)
  end

  # The signals a `signals_in` listener runs an action of this resource for,
  # keyed by that action.
  defp listeners_by_action(resource) do
    resource
    |> Ash.Resource.Info.signal_listeners()
    |> Enum.map(fn listener ->
      {listener.action, "#{inspect(listener.signal_module)}.#{listener.signal}"}
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {action, signals} -> {action, Enum.uniq(Enum.sort(signals))} end)
  end

  # The AshOban triggers and scheduled actions that run an action of this
  # resource, keyed by that action. Triggers carry their queue and schedules
  # their cron, so a consumer can tell how each runs.
  defp oban_edges_by_action(resource) do
    if AshOban in Ash.Resource.Info.extensions(resource) do
      triggers =
        for trigger <- AshOban.Info.oban_triggers(resource) do
          {trigger.action,
           %{
             "kind" => "trigger",
             "name" => Atom.to_string(trigger.name),
             "queue" => trigger.queue && Atom.to_string(trigger.queue)
           }}
        end

      schedules =
        for schedule <- AshOban.Info.oban_scheduled_actions(resource) do
          {schedule.action,
           %{
             "kind" => "schedule",
             "name" => Atom.to_string(schedule.name),
             "cron" => schedule.cron
           }}
        end

      (triggers ++ schedules)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Map.new(fn {action, edges} ->
        {action, Enum.sort_by(edges, &{&1["kind"], &1["name"]})}
      end)
    else
      %{}
    end
  end

  # The recipe packs under `priv/packs/`: a pack's recipe matches an action of
  # the resource it names, by action or by action type, and starts the process
  # it names. `bpmn` carries the process keys and `recipes` the recipe keys,
  # both sorted and deduplicated.
  defp pack_edges_by_action do
    packs_dir = Path.join(:code.priv_dir(:ash_enterprise), "packs")

    if File.dir?(packs_dir) do
      packs_dir
      |> File.ls!()
      |> Enum.sort()
      |> Enum.flat_map(&pack_edges/1)
    else
      []
    end
  end

  # Sobelow reads `@sobelow_skip` out of the source AST, so persisting it (as
  # `GeneratedJSON` does) keeps the annotation in the beam chunk. The read in
  # `pack_edges/1` takes a path the generator derives from `priv/packs/`,
  # never request input.
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  @sobelow_skip ["Traversal.FileModule"]

  defp pack_edges(pack) do
    path = Path.join([packs_dir(), pack, "pack.json"])

    case File.read(path) do
      {:ok, body} ->
        manifest = Jason.decode!(body)
        Enum.map(manifest["recipes"] || [], &{&1, manifest["name"]})

      _ ->
        []
    end
  end

  defp packs_dir, do: Path.join(:code.priv_dir(:ash_enterprise), "packs")

  defp put_pack_edges(entry, pack_edges, resource, action) do
    module = name(resource)

    matches =
      Enum.filter(pack_edges, fn {recipe, _pack} ->
        recipe["match_resource"] == module and matches_action?(recipe, action)
      end)

    entry
    |> put_field(
      "bpmn",
      matches |> Enum.map(&elem(&1, 0)["process_key"]) |> Enum.uniq() |> Enum.sort()
    )
    |> put_field(
      "recipes",
      matches |> Enum.map(&elem(&1, 0)["key"]) |> Enum.uniq() |> Enum.sort()
    )
  end

  defp matches_action?(recipe, action) do
    case recipe["match_action"] do
      nil -> recipe["match_action_type"] == Atom.to_string(action.type)
      name -> name == Atom.to_string(action.name)
    end
  end

  # An edge key is written only when it has entries, so an action with no
  # edges adds no keys to the file.
  defp put_field(entry, _key, nil), do: entry
  defp put_field(entry, _key, []), do: entry
  defp put_field(entry, key, value), do: Map.put(entry, key, value)

  defp relationships(symbols) do
    symbols
    |> Enum.filter(&(&1["kind"] == "relationship"))
    |> Enum.map(fn relationship ->
      %{
        "name" => relationship["name"],
        "type" => relationship["type"],
        "destination" => relationship["destination"]
      }
    end)
    |> Enum.sort_by(& &1["name"])
  end

  defp manifest do
    unless Code.ensure_loaded?(AshAgentTools) do
      raise ArgumentError,
            "AshAgentTools is a dev/test dependency; the ontology overlay must be generated " <>
              "in a dev or test environment"
    end

    AshAgentTools.semantic_manifest(:ash_enterprise)
  end

  # A resource symbol carries its module; every other symbol's id does
  # (`ash:v0:<Module>#<dsl_path>/<name>`, RFC §4.3).
  defp module_of(%{"kind" => "resource", "module" => module}), do: module

  defp module_of(%{"id" => id}) do
    id
    |> String.split("#", parts: 2)
    |> hd()
    |> String.replace_prefix("ash:v0:", "")
  end

  defp name(resource), do: inspect(resource)

  defp inspect_or_nil(nil), do: nil
  defp inspect_or_nil(module), do: inspect(module)

  defp facade?(resource) do
    Code.ensure_loaded?(AshStrangler.Facade.Info) and
      not is_nil(AshStrangler.Facade.Info.source(resource))
  end

  defp generator_version do
    case Application.spec(:ash_enterprise, :vsn) do
      nil -> "0.0.0"
      vsn -> List.to_string(vsn)
    end
  end
end
