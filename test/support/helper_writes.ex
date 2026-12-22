defmodule AshEnterprise.Test.HelperWrites do
  @moduledoc """
  Which test helpers write node-global state, and which test files call them.

  `ScopedEnv.Guard.global_writes/2` reads a test file's own lines, so a write made inside a
  helper under `test/support` is invisible to it. This reads the helpers' syntax instead: a
  function writes when its body makes one of the calls `ScopedEnv.Guard.needles/0` lists, or
  calls a function that does (in its own module, or a public one in another). Aliases and
  imports are resolved; a call built at runtime (`apply/3`, a module in a variable) is not seen.

  Plain file reads, no compilation.
  """

  @doc "The public helpers among `paths` that write node-global state, as `{module, fun}`."
  @spec writers([Path.t()]) :: MapSet.t({module(), atom()})
  def writers(paths) do
    defs = Enum.flat_map(paths, &defs/1)
    direct = for {mod, fun, _public?, calls} <- defs, Enum.any?(calls, &needle?/1), do: {mod, fun}
    writing = spread(defs, MapSet.new(direct))

    for {mod, fun, true, _calls} <- defs,
        {mod, fun} in writing,
        into: MapSet.new(),
        do: {mod, fun}
  end

  @doc "The `writers` the test file at `path` calls, by name or through an `import`."
  @spec called(Path.t(), MapSet.t({module(), atom()})) :: [{module(), atom()}]
  def called(path, writers) do
    ast = path |> File.read!() |> Code.string_to_quoted!()
    aliases = aliases(ast)

    {_ast, imports} =
      Macro.prewalk(ast, [], fn
        {:import, _, [{:__aliases__, _, parts} | _]} = node, acc ->
          {node, [expand(parts, aliases) | acc]}

        node, acc ->
          {node, acc}
      end)

    for {mod, fun} <- calls(ast, :local, aliases),
        hit <- if(mod == :local, do: Enum.map(imports, &{&1, fun}), else: [{mod, fun}]),
        hit in writers,
        uniq: true,
        do: hit
  end

  # A function that calls a writing one writes too.
  defp spread(defs, writing) do
    grown =
      for {mod, fun, _public?, calls} <- defs,
          Enum.any?(calls, &(&1 in writing)),
          into: writing,
          do: {mod, fun}

    if grown == writing, do: writing, else: spread(defs, grown)
  end

  # Each needle is "Module.fun" or ":erlang_module.fun", maybe with a trailing "(".
  defp needle?({mod, fun}) do
    Enum.any?(ScopedEnv.Guard.needles(), fn {needle, _instead} ->
      [needle_mod, needle_fun] = needle |> String.trim_trailing("(") |> String.split(".")
      Atom.to_string(fun) == needle_fun and short_name(mod) == needle_mod
    end)
  end

  defp short_name(mod) when is_atom(mod), do: mod |> inspect() |> String.split(".") |> List.last()
  defp short_name(_mod), do: nil

  # [{module, fun, public?, calls}] for every def in the file, each in its own module.
  defp defs(path), do: path |> File.read!() |> Code.string_to_quoted!() |> defs_in(nil)

  defp defs_in({:defmodule, _, [{:__aliases__, _, parts}, [do: body]]}, _outer),
    do: defs_in(body, {concat(parts), aliases(body)})

  defp defs_in({:__block__, _, nodes}, scope), do: Enum.flat_map(nodes, &defs_in(&1, scope))

  defp defs_in({kind, _, [head, [do: body]]}, {mod, aliases}) when kind in [:def, :defp],
    do: [{mod, fun_name(head), kind == :def, calls(body, mod, aliases)}]

  defp defs_in(_node, _scope), do: []

  defp fun_name({:when, _, [head | _]}), do: fun_name(head)
  defp fun_name({name, _, _}), do: name

  # `{module, fun}` for every call; a local call is `{local, fun}`.
  defp calls(ast, local, aliases) do
    {_ast, acc} =
      Macro.prewalk(ast, [], fn
        {{:., _, [{:__aliases__, _, parts}, fun]}, _, _} = node, acc ->
          {node, [{expand(parts, aliases), fun} | acc]}

        {{:., _, [mod, fun]}, _, _} = node, acc when is_atom(mod) ->
          {node, [{mod, fun} | acc]}

        {fun, _, args} = node, acc when is_atom(fun) and is_list(args) ->
          {node, [{local, fun} | acc]}

        node, acc ->
          {node, acc}
      end)

    acc
  end

  # Short name => module, for `alias A.B`, `alias A.B, as: C` and `alias A.{B, C}`.
  defp aliases(ast) do
    {_ast, acc} =
      Macro.prewalk(ast, %{}, fn
        {:alias, _, [{:__aliases__, _, parts}]} = node, acc ->
          {node, Map.put(acc, List.last(parts), concat(parts))}

        {:alias, _, [{:__aliases__, _, parts}, [as: {:__aliases__, _, [as]}]]} = node, acc ->
          {node, Map.put(acc, as, concat(parts))}

        {:alias, _, [{{:., _, [{:__aliases__, _, base}, :{}]}, _, leaves}]} = node, acc ->
          {node,
           Enum.reduce(leaves, acc, fn {:__aliases__, _, leaf}, acc ->
             Map.put(acc, List.last(leaf), concat(base ++ leaf))
           end)}

        node, acc ->
          {node, acc}
      end)

    acc
  end

  defp expand([head | rest], aliases) when is_atom(head) do
    case Map.fetch(aliases, head) do
      {:ok, mod} when is_atom(mod) and not is_nil(mod) -> Module.concat([mod | rest])
      _not_aliased -> concat([head | rest])
    end
  end

  defp expand(_parts, _aliases), do: nil

  # `__MODULE__.X` and other runtime parts are not resolved.
  defp concat(parts), do: if(Enum.all?(parts, &is_atom/1), do: Module.concat(parts))
end
