defmodule AshEnterprise.Governance.Ontology do
  @moduledoc """
  The generated ontology overlay (`docs/ontology.json`, format
  `ash_enterprise.ontology/1`): one entry per inventoried resource saying what
  kind of backing it has, where its rows live, which actions it offers and how
  it links ([ADR 0081](../../../docs/adr/0081-the-ontology-view-is-derived.md)).

  ## What it is built from

  The resource list is the data inventory's (`DataInventory.resources/0`), so
  the two files describe the same build. Actions and relationships are read
  from the semantic manifest (`AshAgentTools.semantic_manifest/1`). A backing
  facet and its hop chain are read from `ash_strangler`'s declarations
  (`AshStrangler.Facade.Hop.chain/1`); a resource with no other declaration
  is `owned`.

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
  """

  alias AshEnterprise.Governance.{DataInventory, GeneratedJSON}

  @format "ash_enterprise.ontology/1"
  @task "mix ash_enterprise.ontology.overlay"

  @key_order ~w(format note generator manifest_digest digest resources module domain kind
                relation hops actions relationships name action_type primary type destination
                resource source repo schema table)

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

    body = %{
      "format" => @format,
      "note" =>
        "Generated from the compiled declarations by `#{@task}`; do not edit. " <>
          "It describes the code, names no deployment and attests nothing about a running system.",
      "generator" => %{"name" => "ash_enterprise", "version" => generator_version()},
      "manifest_digest" => manifest_digest(manifest, symbols),
      "resources" =>
        DataInventory.resources()
        |> Enum.map(&entry(&1, Map.get(by_module, name(&1), [])))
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
  The backing kind of `resource`, in ADR 0081's precedence where the kind has
  a machine-readable declaration today.
  """
  @spec kind(module()) :: String.t()
  def kind(resource) do
    cond do
      facade?(resource) -> "facade"
      AshStrangler.Info.strangled?(resource) -> "strangled"
      AshStrangler.Migration.union?(resource) -> "union"
      AshStrangler.Migration.derived?(resource) -> "derived"
      true -> "owned"
    end
  end

  defp entry(resource, symbols) do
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
      "relation" => relation(resource),
      "hops" => hops(resource, kind),
      "actions" => actions(symbols),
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

  # A facade and a strangled resource name a hop chain: the facade has no
  # storage, and the strangled resource's rows live in its twin's relation.
  # A hop's `relation` is read from declarations only; its `dataset` would
  # carry the repo's host, port and database and is never touched.
  defp hops(resource, kind) when kind in ["facade", "strangled"] do
    case AshStrangler.Facade.Hop.chain(resource) do
      {:error, reason} ->
        raise ArgumentError,
              "cannot read the hop chain of #{inspect(resource)}: #{inspect(reason)}"

      hops when is_list(hops) ->
        Enum.map(hops, &hop/1)
    end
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

  defp actions(symbols) do
    symbols
    |> Enum.filter(&(&1["kind"] == "action"))
    |> Enum.map(fn action ->
      %{
        "name" => action["name"],
        "action_type" => action["action_type"],
        "primary" => action["primary"]
      }
    end)
    |> Enum.sort_by(&{&1["name"], &1["action_type"]})
  end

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
