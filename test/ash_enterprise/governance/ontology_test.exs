defmodule AshEnterprise.Governance.OntologyTest do
  @moduledoc """
  The generated ontology overlay (`docs/ontology.json`): byte stability, the
  drift check, the absence of deployment configuration, and the backing facet
  of a strangled resource.
  """
  use ExUnit.Case, async: true

  alias AshEnterprise.Governance.{GeneratedJSON, Ontology}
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

  defp paths(value, prefix \\ [])
  defp paths(%{} = map, prefix), do: Enum.flat_map(map, fn {k, v} -> paths(v, prefix ++ [k]) end)
  defp paths(list, prefix) when is_list(list), do: Enum.flat_map(list, &paths(&1, prefix))
  defp paths(_value, prefix), do: [prefix]

  defp manifest_module(%{"kind" => "resource", "module" => module}), do: module

  defp manifest_module(%{"id" => id}) do
    id |> String.split("#", parts: 2) |> hd() |> String.replace_prefix("ash:v0:", "")
  end
end
