defmodule Mix.Tasks.AshEnterprise.PackageRefs do
  @shortdoc "Set each docs/packages.json ref and purpose from the pinned dependency"

  @moduledoc """
  Sets the `ref` of every package and fork in `docs/packages.json` to the
  commit `mix.lock` pins for it, and the `purpose` of every package to the
  `description` in that dependency's own `mix.exs`. What a package is has one
  owner, the package: change it there, bump the pin, and run this.

      mix ash_enterprise.package_refs           # rewrite what moved
      mix ash_enterprise.package_refs --check   # fail if anything is behind

  Run it in the same commit as any `mix deps.update` of a first-party package
  or fork. `test/ash_enterprise/site_data_test.exs` fails on every CI run until
  the refs match, and twice a pin bump pushed without it turned main red for
  everyone; `scripts/pre-ci` runs the check so it shows before CI does.

  Only refs and purposes change. A package whose `mix.exs` has no description
  keeps the purpose written here. A new commit can also change a row's `version` or
  `stated_status`, so the task lists the rows it moved: re-read those two
  fields at the new commit. A package that appears or disappears in `mix.lock`
  needs a row added or removed by hand; the site data test names it.

  The file is rewritten line for line, so its layout and every other field
  stay exactly as they were and the diff shows only what moved. Each dependency's
  `mix.exs` is evaluated to read its description; nothing is compiled or started.
  """

  use Mix.Task

  alias AshEnterprise.Mix.Helpers

  @requirements ["loadpaths"]

  @path "docs/packages.json"
  @lock "mix.lock"

  # The same reading of the lock as site_data_test.exs: a first-party package or
  # fork is a git dependency in one of our own repositories.
  @ours "https://github.com/lukegalea/"

  @impl Mix.Task
  def run(argv) do
    opts = Helpers.parse_opts!(__MODULE__, argv, check: :boolean)
    refs = @lock |> Mix.Dep.Lock.read() |> lock_refs()

    text = File.read!(@path)

    {:ok, synced, moved} = sync(text, refs)
    {:ok, synced, reworded} = sync_purposes(synced, text |> package_names() |> descriptions())
    changes = moved ++ reworded

    cond do
      changes == [] ->
        Mix.shell().info("#{@path}: every ref and purpose matches its pinned dependency.")

      Keyword.get(opts, :check, false) ->
        Mix.shell().error("""
        #{@path} is behind the pinned dependencies:
        #{describe(changes)}
        Run `mix ash_enterprise.package_refs`, re-read each moved row's version and
        stated_status at the new commit, and commit the file with the pin bump.
        """)

        exit({:shutdown, 1})

      true ->
        File.write!(@path, synced)

        Mix.shell().info("""
        Rewrote #{@path}:
        #{describe(changes)}
        Re-read each moved row's version and stated_status at the new commit.
        """)
    end
  end

  @doc """
  The commit pinned for each first-party git dependency, by package name, from
  the lock map mix reads out of `mix.lock`.
  """
  @spec lock_refs(map()) :: %{String.t() => String.t()}
  def lock_refs(lock) do
    for {name, {:git, @ours <> _, sha, _opts}} <- lock, into: %{}, do: {to_string(name), sha}
  end

  @doc """
  Rewrites the refs in `text`, the contents of `docs/packages.json`, to the
  commits in `refs`.

  Returns the new text and one `{name, old_ref, new_ref}` per row that moved,
  in file order. Rows whose name `refs` does not know are left alone.
  """
  @spec sync(String.t(), %{String.t() => String.t()}) ::
          {:ok, String.t(), [{String.t(), String.t() | nil, String.t()}]}
  def sync(text, refs) do
    data = Jason.decode!(text)

    changes =
      for section <- ["packages", "forks"],
          %{"name" => name, "ref" => ref} <- Map.get(data, section, []),
          Map.has_key?(refs, name),
          ref != refs[name],
          do: {name, ref, refs[name]}

    synced = Enum.reduce(changes, text, &replace_ref/2)

    verify!(data, Jason.decode!(synced), refs)
    {:ok, synced, changes}
  end

  @doc """
  Each package's `description`, on one line, from the `mix.exs` of its checkout, for
  those of `names` that have one.
  """
  @spec descriptions([String.t()]) :: %{String.t() => String.t()}
  def descriptions(names) do
    for name <- names,
        path = Path.join(Mix.Project.deps_path(), name),
        File.exists?(Path.join(path, "mix.exs")),
        description = description(name, path),
        into: %{},
        do: {name, description}
  end

  # The names are the rows of the committed file, and Mix names a project by its app.
  defp description(name, path) do
    app = Enum.find(Mix.Dep.Lock.read() |> Map.keys(), &(to_string(&1) == name))

    case app && Mix.Project.in_project(app, path, fn _ -> Mix.Project.config()[:description] end) do
      text when is_binary(text) -> text |> String.split() |> Enum.join(" ")
      _none -> nil
    end
  end

  defp package_names(text),
    do: text |> Jason.decode!() |> Map.fetch!("packages") |> Enum.map(& &1["name"])

  @doc """
  Rewrites the purposes in `text` to `purposes`, by package name.

  Returns the new text and one `{name, old, new}` per row that changed, in file order.
  """
  @spec sync_purposes(String.t(), %{String.t() => String.t()}) ::
          {:ok, String.t(), [{String.t(), String.t(), String.t()}]}
  def sync_purposes(text, purposes) do
    data = Jason.decode!(text)

    changes =
      for %{"name" => name, "purpose" => old} <- data["packages"],
          new = purposes[name],
          new != old,
          do: {name, old, new}

    synced = Enum.reduce(changes, text, &replace_purpose/2)

    expected =
      Map.update!(data, "packages", fn rows ->
        Enum.map(rows, fn
          %{"purpose" => old, "name" => name} = row ->
            Map.put(row, "purpose", purposes[name] || old)

          row ->
            row
        end)
      end)

    if Jason.decode!(synced) != expected do
      Mix.raise("#{@path}: the rewrite changed more than the purposes; set them by hand.")
    end

    {:ok, synced, changes}
  end

  # A purpose is one line of the file, the first "purpose" after the row's name.
  defp replace_purpose({name, _old, new}, text) do
    pattern = ~r/("name":\s*"#{Regex.escape(name)}"[^{}]*?"purpose":\s*)"(?:[^"\\]|\\.)*"/
    Regex.replace(pattern, text, fn _all, head -> head <> Jason.encode!(new) end, global: false)
  end

  # The row's "ref" is the first one after its "name", before the row closes:
  # rows hold no nested objects, so `[^{}]` cannot run into the next row.
  # A package that has just become a git dependency has a null ref.
  defp replace_ref({name, old, new}, text) do
    pattern =
      ~r/("name":\s*"#{Regex.escape(name)}"[^{}]*?"ref":\s*)#{Regex.escape(Jason.encode!(old))}/

    if Regex.match?(pattern, text) do
      Regex.replace(pattern, text, "\\g{1}\"#{new}\"", global: false)
    else
      Mix.raise("#{@path}: could not find the ref line of #{name}; set it by hand.")
    end
  end

  # The rewrite must change exactly the refs it meant to and nothing else.
  defp verify!(before, after_sync, refs) do
    expected =
      Enum.reduce(["packages", "forks"], before, fn section, acc ->
        move_section(acc, section, refs)
      end)

    if after_sync != expected do
      Mix.raise("#{@path}: the rewrite changed more than the refs; set them by hand.")
    end
  end

  defp move_section(data, section, refs) when is_map_key(data, section),
    do: Map.update!(data, section, &Enum.map(&1, fn row -> moved(row, refs) end))

  defp move_section(data, _section, _refs), do: data

  defp moved(%{"name" => name, "ref" => _} = row, refs) when is_map_key(refs, name),
    do: Map.put(row, "ref", refs[name])

  defp moved(row, _refs), do: row

  defp describe(changes) do
    Enum.map_join(changes, "\n", fn {name, old, new} ->
      "  #{name}: #{String.slice(old || "none", 0, 12)} -> #{String.slice(new, 0, 12)}"
    end)
  end
end
