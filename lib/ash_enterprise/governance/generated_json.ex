defmodule AshEnterprise.Governance.GeneratedJSON do
  @moduledoc """
  The one writer behind this application's generated JSON files
  (`docs/data-inventory.json`, `docs/ontology.json`).

  A generated file is a projection of the compiled declarations, so it is only
  useful when two builds of the same code produce the same bytes and CI can
  say whether a committed file is what the code would write now. Both
  properties live here, once:

    * `encode/2` writes pretty JSON with a caller-supplied key order, then
      sorts every other key, so declaration order never moves the file;
    * `digest/1` is the `sha256:` of the canonical form (keys sorted, no
      insignificant whitespace) of the same data, which is the number a
      consumer compares across builds;
    * `check!/3` is the `--check` verdict: it fails when the committed file
      differs from what the declarations render, naming the task that
      regenerates it.

  The key order is a per-file presentation choice, never semantics. Each
  generator passes its own and this module keeps the rest sorted.
  """

  # Sobelow reads `@sobelow_skip` out of the source AST, so nothing in the
  # compiled module ever consults it and Elixir reports it as "set but never
  # used" -- which `--warnings-as-errors` turns into a failed build. Persisting
  # it writes the value into the beam's attribute chunk, which counts as a use.
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  @doc """
  Encodes `document` as pretty JSON with keys ranked by `key_order` first and
  every unranked key alphabetical, so the file is byte-stable.
  """
  @spec encode(map(), [String.t()]) :: String.t()
  def encode(document, key_order \\ []) do
    document
    |> ordered(key_order)
    |> Jason.encode!(pretty: true)
    |> Kernel.<>("\n")
  end

  @doc """
  Canonical JSON of `document`: keys sorted alphabetically at every depth and
  no insignificant whitespace. This is the form `digest/1` hashes.
  """
  @spec canonical(term()) :: String.t()
  def canonical(document), do: document |> ordered([]) |> Jason.encode!()

  @doc """
  The digest of `document`, as `"sha256:"` and the lowercase hex of the
  SHA-256 of its canonical form.
  """
  @spec digest(term()) :: String.t()
  def digest(document) do
    "sha256:" <> (:crypto.hash(:sha256, canonical(document)) |> Base.encode16(case: :lower))
  end

  @doc """
  Fails unless `path` holds exactly `content`.

  `regenerate` is the command a reader runs, so the message says how to fix
  the drift rather than only that it exists. When both sides parse as JSON it
  also says where they disagree — the first differing paths and the digests of
  each side — so a reader can tell whether one entry moved or the whole file
  re-rendered, before regenerating.
  """
  # `path` is the task's own module attribute (`docs/ontology.json`,
  # `docs/data-inventory.json`) or a test's tmp file — a path the operator or
  # the test chose, never request input.
  @sobelow_skip ["Traversal.FileModule"]
  @spec check!(Path.t(), String.t(), String.t()) :: :ok
  def check!(path, content, regenerate) do
    if File.exists?(path) and File.read!(path) == content do
      Mix.shell().info("#{path} is current.")
    else
      Mix.shell().error("""

      #{path} is out of date with the declarations it is generated from.

      #{drift_report(path, content)}
      Run `#{regenerate}` and commit the result.
      """)

      exit({:shutdown, 1})
    end
  end

  @max_paths 5

  defp drift_report(path, content) do
    committed = if File.exists?(path), do: File.read!(path)

    with {:ok, %{} = committed_map} <- Jason.decode(committed || ""),
         {:ok, %{} = built_map} <- Jason.decode(content),
         differing when differing != [] <- first_paths(committed_map, built_map) do
      [
        "The first differences, by path:\n",
        Enum.map_join(differing, "\n", fn
          {p, :added} -> "  + #{p} (only in what would be written)"
          {p, :removed} -> "  - #{p} (only in the committed file)"
          {p, :changed, a, b} -> "  ~ #{p}: committed #{short(a)}, would write #{short(b)}"
        end),
        "\n\n",
        "Recorded digest #{committed_map["digest"]}, would write #{built_map["digest"]}; ",
        "recorded manifest_digest #{committed_map["manifest_digest"]}, would write #{built_map["manifest_digest"]}.\n"
      ]
    else
      _ -> ""
    end
  end

  defp first_paths(committed, built) do
    walk_map(committed, built, [])
    |> Enum.take(@max_paths)
  end

  # Depth-first, keys sorted, so the report is stable across runs. Lists of
  # entries keyed by `module`, `name` or `id` are compared by that key, so a
  # report names the entry that moved, not an offset.
  defp walk_map(committed, built, prefix) when is_map(committed) and is_map(built) do
    (Map.keys(committed) ++ Map.keys(built))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(fn key ->
      path = prefix ++ [key]
      committed_value = Map.get(committed, key, :absent)
      built_value = Map.get(built, key, :absent)
      diff(path, committed_value, built_value)
    end)
  end

  defp diff(_path, value, value), do: []
  defp diff(path, :absent, _built_value), do: [{join(path), :added}]
  defp diff(path, _committed_value, :absent), do: [{join(path), :removed}]

  defp diff(path, %{} = committed_value, %{} = built_value),
    do: walk_map(committed_value, built_value, path)

  defp diff(path, committed_value, built_value)
       when is_list(committed_value) and is_list(built_value) do
    committed_keys = Enum.map(committed_value, &entry_key/1)
    built_keys = Enum.map(built_value, &entry_key/1)

    cond do
      committed_keys == built_keys and Enum.all?(committed_keys, &(&1 != nil)) ->
        committed_value
        |> Enum.zip(built_value)
        |> Enum.with_index(fn {c, b}, i ->
          diff(path ++ ["#{Enum.at(committed_keys, i)}"], c, b)
        end)
        |> List.flatten()

      length(committed_value) == length(built_value) ->
        committed_value
        |> Enum.zip(built_value)
        |> Enum.with_index(fn {c, b}, i -> diff(path ++ ["#{i}"], c, b) end)
        |> List.flatten()

      true ->
        [
          {join(path), :changed, "a list of #{length(committed_value)}",
           "a list of #{length(built_value)}"}
        ]
    end
  end

  defp diff(path, committed_value, built_value),
    do: [{join(path), :changed, committed_value, built_value}]

  defp entry_key(%{"module" => module}), do: module
  defp entry_key(%{"name" => name}), do: name
  defp entry_key(%{"id" => id}), do: id
  defp entry_key(_), do: nil

  defp join(path), do: Enum.join(path, ".")

  defp short(value) do
    value |> Jason.encode!() |> String.slice(0, 120)
  end

  defp ordered(%{} = map, key_order) do
    pairs =
      map
      |> Enum.sort_by(fn {k, _} -> {Enum.find_index(key_order, &(&1 == k)) || 999, k} end)
      |> Enum.map(fn {k, v} -> {k, ordered(v, key_order)} end)

    Jason.OrderedObject.new(pairs)
  end

  defp ordered(list, key_order) when is_list(list), do: Enum.map(list, &ordered(&1, key_order))
  defp ordered(other, _key_order), do: other
end
