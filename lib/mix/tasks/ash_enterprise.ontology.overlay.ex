defmodule Mix.Tasks.AshEnterprise.Ontology.Overlay do
  @shortdoc "Generate docs/ontology.json from the semantic manifest and the strangler declarations"

  @moduledoc """
  Writes the ontology overlay to `docs/ontology.json`.

      mix ash_enterprise.ontology.overlay           # rewrite the file
      mix ash_enterprise.ontology.overlay --check   # fail if the file is out of date

  The overlay is read from the same resource list as the data inventory, from
  the semantic manifest (`AshAgentTools.semantic_manifest/1`), from
  `ash_strangler`'s facade, strangler, union and derived declarations, from
  the host lists in `BackingDeclarations` and from the recipe packs under
  `priv/packs/`. It is a committed,
  generated file because `ash_agent_tools` is a dev and test dependency: the
  file, not the generator, is what a release carries. `--check` fails when the
  committed file is not what the declarations render now, the way
  `mix ash_enterprise.data_inventory --check` does for the inventory.

  It never writes a host, port or database: a hop carries its declared
  `relation` (`%{repo, schema, table}`), not the package's deployment-scoped
  `dataset`.
  """

  use Mix.Task

  alias AshEnterprise.Governance.{GeneratedJSON, Ontology}

  @requirements ["app.config"]

  @target "docs/ontology.json"

  @impl Mix.Task
  def run(argv) do
    {opts, _rest} = OptionParser.parse!(argv, strict: [check: :boolean])
    Mix.Task.run("compile")

    content = render()

    cond do
      opts[:check] ->
        check(@target, content)

      File.exists?(@target) and File.read!(@target) == content ->
        Mix.shell().info("#{@target} is current.")

      true ->
        File.write!(@target, content)
        Mix.shell().info("Wrote #{@target}.")
    end
  end

  @doc "The file's content for `document` (default: the one built from the declarations)."
  @spec render(map()) :: String.t()
  def render(document \\ Ontology.build()), do: Ontology.encode(document)

  @doc "The committed file's path, relative to the project root."
  @spec path() :: String.t()
  def path, do: @target

  @doc """
  The `--check` verdict for `path` holding `content`: `:ok` when it is current,
  otherwise the failure the task reports and exit.
  """
  @spec check(Path.t(), String.t()) :: :ok
  def check(path, content), do: GeneratedJSON.check!(path, content, Ontology.task())
end
