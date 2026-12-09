defmodule AshEnterprise.Governance.OntologyTest do
  @moduledoc """
  The generated ontology overlay (`docs/ontology.json`): byte stability, the
  drift check, the absence of deployment configuration, and the backing facet
  of a strangled resource.
  """
  use ExUnit.Case, async: true

  alias AshEnterprise.Governance.{BackingDeclarations, DataInventory, GeneratedJSON, Ontology}
  alias Mix.Tasks.AshEnterprise.Ontology.Overlay, as: Task

  @root Path.expand("../../..", __DIR__)

  describe "determinism" do
    test "two builds of the same code render the same bytes" do
      assert Ontology.encode(Ontology.build()) == Ontology.encode(Ontology.build())
    end

    test "the digest is the sha256 of the canonical body without the digest key" do
      document = Ontology.build()

      assert document["digest"] == GeneratedJSON.digest(Map.delete(document, "digest"))
      assert String.starts_with?(document["digest"], "sha256:")
      assert document["manifest_digest"] =~ ~r/^sha256:[0-9a-f]{64}$/
    end

    test "the recorded manifest digest covers exactly the inventoried symbols" do
      # The manifest scans every compiled module, and under MIX_ENV=test that
      # includes resources defined under test/ (the agent-spike resources, the
      # conformance widgets). The overlay attests only what it was built from,
      # so a digest over the whole manifest — environment-dependent — fails
      # here, and the recorded digest must be the inventoried view's.
      manifest = AshAgentTools.semantic_manifest(:ash_enterprise)
      inventoried = MapSet.new(AshEnterprise.Governance.DataInventory.resources(), &inspect/1)

      symbols =
        Enum.filter(manifest["symbols"], fn symbol ->
          MapSet.member?(inventoried, manifest_module(symbol))
        end)

      refute Enum.count(manifest["symbols"]) == Enum.count(symbols)

      digest =
        manifest
        |> Map.delete("hashes")
        |> Map.put("symbols", symbols)
        |> GeneratedJSON.digest()

      assert Ontology.build()["manifest_digest"] == digest
    end

    test "the document is the format the ADR names, sorted by module" do
      document = Ontology.build()

      assert document["format"] == "ash_enterprise.ontology/1"
      assert document["resources"] == Enum.sort_by(document["resources"], & &1["module"])
      assert document["generator"]["version"] != nil
    end
  end

  describe "drift" do
    test "mix ash_enterprise.ontology.overlay --check passes on the committed file" do
      content = File.read!(Path.join(@root, Task.path()))

      assert content == Task.render()

      output = ExUnit.CaptureIO.capture_io(fn -> Task.check(Task.path(), content) end)
      assert output =~ "is current"
    end

    test "--check fails on a touched file" do
      content = Task.render()
      touched = String.replace(content, ~r/"digest": "sha256:[0-9a-f]+"/, ~s("digest": "touched"))

      path =
        Path.join(System.tmp_dir!(), "ontology-check-#{System.unique_integer([:positive])}.json")

      File.write!(path, touched)

      try do
        assert ExUnit.CaptureIO.capture_io(:stderr, fn ->
                 assert catch_exit(Task.check(path, content)) == {:shutdown, 1}
               end) =~ "out of date"
      after
        File.rm(path)
      end
    end
  end

  describe "deployment configuration" do
    test "no entry carries a host, port, database or dataset key" do
      document = @root |> Path.join(Task.path()) |> File.read!() |> Jason.decode!()

      forbidden = ~w(host hostname port database dataset)

      for path <- paths(document), List.last(path) in forbidden do
        flunk("the overlay carries #{inspect(List.last(path))} at #{Enum.join(path, ".")}")
      end

      flat = inspect(document)
      refute flat =~ "5432"
      refute flat =~ "postgres://"
    end
  end

  describe "backing facets" do
    test "a strangled resource's hop names the relation its declaration gives, and no dataset" do
      document = Ontology.build()

      entry =
        Enum.find(document["resources"], &(&1["module"] == "AshEnterprise.Legacy.User"))

      assert entry["kind"] == "strangled"
      assert [hop] = entry["hops"]
      assert hop["kind"] == "strangled"
      refute Map.has_key?(hop, "mapping_version")

      twin = AshStrangler.Info.twin(AshEnterprise.Legacy.User)

      assert hop["relation"] == %{
               "repo" => inspect(AshPostgres.DataLayer.Info.repo(twin)),
               "schema" => AshPostgres.DataLayer.Info.schema(twin) || "public",
               "table" => AshPostgres.DataLayer.Info.table(twin)
             }

      refute Map.has_key?(hop, "dataset")
      refute Map.has_key?(hop, "edges")

      assert entry["relation"]["table"] ==
               AshPostgres.DataLayer.Info.table(AshEnterprise.Legacy.User)
    end

    test "a facade carries no storage and its chain's owned hop names the relation its declaration gives" do
      document = Ontology.build()

      entry =
        Enum.find(
          document["resources"],
          &(&1["module"] == "AshEnterprise.Credentialing.VerifiableCredential")
        )

      assert entry["kind"] == "facade"
      assert entry["relation"] == nil

      assert [facade_hop, owned_hop] = entry["hops"]
      assert facade_hop["kind"] == "facade"
      assert facade_hop["source"] == "AshEnterprise.Credentialing.Credential"
      assert facade_hop["relation"] == nil
      assert owned_hop["kind"] == "owned"
      assert owned_hop["resource"] == "AshEnterprise.Credentialing.Credential"

      assert owned_hop["relation"] == %{
               "repo" =>
                 inspect(AshPostgres.DataLayer.Info.repo(AshEnterprise.Credentialing.Credential)),
               "schema" =>
                 AshPostgres.DataLayer.Info.schema(AshEnterprise.Credentialing.Credential) ||
                   "public",
               "table" => AshPostgres.DataLayer.Info.table(AshEnterprise.Credentialing.Credential)
             }

      for hop <- entry["hops"] do
        refute Map.has_key?(hop, "dataset")
        refute Map.has_key?(hop, "edges")
        refute Map.has_key?(hop, "mapping_version")
      end
    end

    test "every inventoried resource has an entry, and an owned one names its relation" do
      document = Ontology.build()
      names = Enum.map(document["resources"], & &1["module"])

      assert names == Enum.sort(names)

      for resource <- AshEnterprise.Governance.DataInventory.resources() do
        assert inspect(resource) in names
      end

      owned =
        Enum.find(document["resources"], &(&1["kind"] == "owned" and &1["relation"] != nil))

      assert owned["hops"] == []
      assert %{"repo" => _, "schema" => _, "table" => _} = owned["relation"]
    end

    test "actions and relationships are read from the manifest" do
      document = Ontology.build()

      organization =
        document["resources"]
        |> Enum.find(&(&1["module"] == "AshEnterprise.Accounts.Organization"))

      assert Enum.any?(organization["actions"], &(&1["action_type"] == "read" and &1["primary"]))
      assert Enum.all?(organization["actions"], &Map.has_key?(&1, "name"))

      user = document["resources"] |> Enum.find(&(&1["module"] == "AshEnterprise.Accounts.User"))

      assert Enum.any?(user["relationships"])

      assert Enum.all?(user["relationships"], fn relationship ->
               Map.has_key?(relationship, "name") and Map.has_key?(relationship, "type") and
                 Map.has_key?(relationship, "destination")
             end)
    end
  end

  defp entry(document, module), do: Enum.find(document["resources"], &(&1["module"] == module))

  defp action_entry(document, module, name) do
    document
    |> entry(module)
    |> Map.fetch!("actions")
    |> Enum.find(&(&1["name"] == name))
  end

  describe "backing facet kinds" do
    test "the facet kinds come in ADR 0081's precedence, each from a declaration" do
      document = Ontology.build()

      assert entry(document, "AshEnterprise.Credentialing.VerifiableCredential")["kind"] ==
               "facade"

      assert entry(document, "AshEnterprise.Legacy.User")["kind"] == "strangled"
      assert entry(document, "AshEnterprise.Canonical.CalendarEvent")["kind"] == "projected"
      assert entry(document, "AshEnterprise.Canonical.Person")["kind"] == "folded"

      kinds = Enum.uniq(Enum.map(document["resources"], & &1["kind"]))
      assert Enum.all?(kinds, &(&1 in ~w(facade strangled union derived projected folded owned)))
    end

    test "a strangled facet carries its declared phase" do
      assert Ontology.build()
             |> entry("AshEnterprise.Legacy.User")
             |> Map.fetch!("phase") == "read_from_legacy"

      owned = Enum.find(Ontology.build()["resources"], &(&1["kind"] == "owned"))
      assert owned["phase"] == nil
    end

    test "a projected facet's hop names the recorded source with its relation parts" do
      hop =
        Ontology.build()
        |> entry("AshEnterprise.Canonical.CalendarEvent")
        |> Map.fetch!("hops")

      assert [%{"kind" => "projected", "resource" => "AshEnterprise.Ingestion.SourceObject"}] =
               hop

      assert %{"repo" => _, "schema" => _, "table" => _} = hd(hop)["relation"]
    end

    test "a folded facet's hop names the assertion source and lists the folded attributes" do
      hop =
        Ontology.build()
        |> entry("AshEnterprise.Canonical.Person")
        |> Map.fetch!("hops")

      assert [
               %{
                 "kind" => "folded",
                 "resource" => "AshEnterprise.Mdm.AttributeAssertion",
                 "attributes" => attributes
               }
             ] = hop

      assert Enum.sort(attributes) == ["email", "name"]
    end

    test "the folded host list is what the fold's code declares" do
      declaration =
        Enum.find(BackingDeclarations.folded(), &(&1.resource == AshEnterprise.Canonical.Person))

      assert declaration.fold == AshEnterprise.Mdm.Refold

      assert Enum.map(declaration.attributes, &to_string/1) ==
               AshEnterprise.Mdm.Refold.attributes()

      assert declaration.source == AshEnterprise.Mdm.AttributeAssertion

      # The golden resource the MDM merge itself names is the folded one.
      assert declaration.resource == AshEnterprise.Canonical.Person
      assert Code.ensure_loaded?(declaration.fold)
    end

    test "the projected host list is a projector the host actually runs" do
      for declaration <- BackingDeclarations.projected() do
        assert declaration.projector.systems() != []
        assert declaration.system in declaration.projector.systems()
        assert Code.ensure_loaded?(declaration.source)
      end
    end
  end

  describe "action edges" do
    test "an action's effects carry its declared writes" do
      document = Ontology.build()

      cursor =
        document
        |> entry("AshEnterprise.Audit.ExportCursor")
        |> Map.fetch!("actions")

      advance = Enum.find(cursor, &(&1["name"] == "advance"))

      assert %{"op" => "atomic_update", "target" => "exported_count"} in advance["effects"]
      assert Enum.any?(advance["effects"], &(&1["op"] == "attribute_write"))

      assert Enum.all?(Enum.flat_map(document["resources"], & &1["actions"]), fn action ->
               effects = Map.get(action, "effects", [])
               Enum.all?(effects, &(is_map_key(&1, "op") and is_map_key(&1, "target")))
             end)
    end

    test "an action's consequence and posture are read from its effects declaration" do
      document = Ontology.build()

      read =
        document
        |> entry("AshEnterprise.Accounts.Organization")
        |> Map.fetch!("actions")
        |> Enum.find(&(&1["action_type"] == "read"))

      assert read["consequence"] == "read"

      declared =
        Enum.flat_map(document["resources"], & &1["actions"])
        |> Enum.filter(&Map.has_key?(&1, "posture"))

      # Every action with a declared posture names an approval the declaration allows.
      assert Enum.all?(declared, fn action ->
               action["posture"]["approval"] in ~w(none confirm four_eyes)
             end)
    end

    test "an Oban edge names the trigger or schedule that runs the action" do
      task =
        Ontology.build()
        |> entry("AshEnterprise.Canonical.Task")
        |> Map.fetch!("actions")
        |> Enum.find(&(&1["name"] == "reassess_judgments"))

      assert [%{"kind" => "trigger", "name" => "reassess_judgments", "queue" => queue}] =
               task["oban"]

      assert is_binary(queue)
    end

    test "BPMN and recipe edges come from the packs under priv/packs" do
      document = Ontology.build()

      open = action_entry(document, "AshEnterprise.Automation.Incident", "open")

      assert "incident.triage" in open["bpmn"]
      assert "incident.triage.opened" in open["recipes"]

      # An action no pack recipe matches carries no such keys.
      read =
        document
        |> entry("AshEnterprise.Accounts.Organization")
        |> Map.fetch!("actions")
        |> Enum.find(&(&1["action_type"] == "read"))

      refute Map.has_key?(read, "bpmn")
      refute Map.has_key?(read, "recipes")
    end

    test "signal and listener edges come from the emit and signals_in declarations" do
      actions = Ontology.actions(AshEnterprise.Test.OntologyEdges.Widget)

      create = Enum.find(actions, &(&1["name"] == "create_with_signal"))
      assert create["emits"] == ["AshEnterprise.Test.OntologyEdges.Signals.widget_created"]

      handle = Enum.find(actions, &(&1["name"] == "handle_widget_created"))
      assert handle["listens"] == ["AshEnterprise.Test.OntologyEdges.Signals.widget_created"]

      refute Map.has_key?(create, "listens")
      refute Map.has_key?(handle, "emits")
    end
  end

  describe "section coverage" do
    test "every Spark section the inventoried resources use has a mapping" do
      section_map = Ontology.section_map()
      used = Enum.flat_map(DataInventory.resources(), &sections_of/1) |> Enum.uniq()

      assert used != []

      for section <- used do
        assert Map.has_key?(section_map, section),
               "no mapping for Spark section #{section}: the overlay would silently ignore it"
      end
    end
  end

  defp paths(value, prefix \\ [])
  defp paths(%{} = map, prefix), do: Enum.flat_map(map, fn {k, v} -> paths(v, prefix ++ [k]) end)
  defp paths(list, prefix) when is_list(list), do: Enum.flat_map(list, &paths(&1, prefix))
  defp paths(_value, prefix), do: [prefix]

  defp manifest_module(%{"kind" => "resource", "module" => module}), do: module

  defp manifest_module(%{"id" => id}) do
    id |> String.split("#", parts: 2) |> hd() |> String.replace_prefix("ash:v0:", "")
  end

  defp sections_of(resource) do
    [Ash.Resource.Dsl | Ash.Resource.Info.extensions(resource)]
    |> Enum.flat_map(fn extension ->
      extension.sections()
      |> List.wrap()
      |> Enum.map(fn section -> inspect(extension) <> "." <> Atom.to_string(section.name) end)
    end)
  end
end
