defmodule AshEnterprise.Process.Preparations.Versions do
  @moduledoc """
  The rows of `AshEnterprise.Process.Version`.

  The organization's own definitions are read as the reader, the platform's through the
  resolver's named read. What is in use is asked of `AshEnterprise.Process.Resolver.runs/3` once
  per key. A key whose version in use the reader may not read is left out. Which platform version
  an organization uses is that organization's: read in a tenant that is not the reader's own,
  this answers nothing.

  A query that names one row, one key or one kind works out only that much.

  ## A row read before something changed

  The id of a row says what was in use when it was read. Asked for an id whose mark is no longer
  current, this answers the row as it was seen: the write compares the two and refuses in words
  that say why (`AshEnterprise.Process.Changes.UseVersion`), where a row that had vanished would
  only be "not found".
  """

  use Ash.Resource.Preparation

  require Ash.Query

  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Process.{Binding, Resolver, Version}
  alias AshEnterprise.Security.ActorContext

  @resources %{
    process: AshEnterprise.Bpmn.Definition,
    decision: AshEnterprise.Decisions.Definition
  }

  # The documents and compiled graphs are not read for a list of versions.
  @fields [:id, :key, :version, :status, :organization_id, :updated_at]

  @impl true
  def prepare(query, _opts, _context) do
    Ash.Query.before_action(query, fn query ->
      context = query.context[:private] || %{}
      actor = context[:actor]
      own? = not is_nil(query.tenant) and ActorContext.tenant(actor) == query.tenant
      Ash.DataLayer.Simple.set_data(query, if(own?, do: rows(query, actor), else: []))
    end)
  end

  defp rows(query, actor) do
    may? = Ash.can?({Binding, :use_version}, actor, tenant: query.tenant)

    query
    |> wanted()
    |> Enum.flat_map(fn {kind, key, seen} -> versions(kind, key, seen, actor, query.tenant) end)
    |> Enum.sort_by(&{&1.kind == :decision, &1.key, &1.source == :platform, -&1.version})
    |> Enum.with_index(fn row, position ->
      struct!(row, position: position, offered?: may? and row.offered?)
    end)
  end

  # What the query asks for: `{kind, key or nil, {definition id, mark} or nil}`.
  defp wanted(%{tenant: tenant} = query) do
    with {:ok, id} <- equals(query, :id),
         {:ok, kind, definition_id, seen} <- Version.parse(id),
         {:ok, definition} <- Resolver.definition(kind, definition_id, tenant) do
      [{kind, definition.key, {definition_id, seen}}]
    else
      :error -> for kind <- kinds(equals(query, :kind)), do: {kind, key(query), nil}
      {:error, _no_such_version} -> []
    end
  end

  defp kinds({:ok, kind}) when kind in [:process, :decision], do: [kind]
  defp kinds(_any), do: [:process, :decision]

  defp key(query) do
    case equals(query, :key) do
      {:ok, key} when is_binary(key) -> key
      _any -> nil
    end
  end

  # Only an equality that every row has to meet narrows what is worked out.
  defp equals(%{filter: %{expression: expression}}, field) do
    expression |> conjuncts() |> Enum.find_value(:error, &equality(&1, field))
  end

  defp equals(_unfiltered, _field), do: :error

  defp conjuncts(%Ash.Query.BooleanExpression{op: :and, left: left, right: right}),
    do: conjuncts(left) ++ conjuncts(right)

  defp conjuncts(expression), do: [expression]

  defp equality(%Ash.Query.Operator.Eq{left: %Ash.Query.Ref{} = ref, right: value}, field) do
    if Ash.Query.Ref.name(ref) == field and ref.relationship_path == [] and
         not Ash.Expr.expr?(value),
       do: {:ok, value}
  end

  defp equality(
         %Ash.Query.Operator.In{left: %Ash.Query.Ref{} = ref, right: %MapSet{} = values},
         field
       ) do
    if Ash.Query.Ref.name(ref) == field and ref.relationship_path == [] and
         MapSet.size(values) == 1,
       do: {:ok, values |> MapSet.to_list() |> hd()}
  end

  defp equality(_other, _field), do: nil

  defp versions(kind, key, asked, actor, tenant) do
    bindings = bindings(kind, tenant)

    own = own(kind, key, actor, tenant)

    platform =
      if tenant == Resolver.platform_tenant(), do: [], else: Resolver.platform_versions(kind, key)

    (own ++ platform)
    |> Enum.group_by(& &1.key)
    |> Enum.flat_map(fn {key, definitions} ->
      rows_of_key(kind, definitions, bindings[key], asked, tenant)
    end)
  end

  defp rows_of_key(kind, [%{key: key} | _] = definitions, binding, asked, tenant) do
    runs = Resolver.runs(kind, key, tenant)

    if is_nil(runs) or Enum.any?(definitions, &(&1.id == runs.id)) do
      mark = Version.mark(binding, runs)

      for definition <- definitions,
          listed?(definition, runs, asked),
          do: row(kind, definition, runs, {seen(asked, definition, mark), mark}, tenant)
    else
      []
    end
  end

  defp listed?(%{status: :published}, _runs, _asked), do: true
  defp listed?(%{id: id}, %{id: id}, _asked), do: true
  defp listed?(%{id: id}, _runs, {id, _seen}), do: true
  defp listed?(_retired, _runs, _asked), do: false

  # The mark the asked-for row was read with, else the current one.
  defp seen({id, seen}, %{id: id}, _mark), do: seen
  defp seen(_asked, _definition, mark), do: mark

  defp row(kind, definition, runs, {seen, mark}, tenant) do
    in_use? = not is_nil(runs) and runs.id == definition.id

    %Version{
      id: Version.id(kind, definition.id, seen),
      kind: kind,
      definition_id: definition.id,
      key: definition.key,
      version: definition.version,
      source: if(definition.organization_id == tenant, do: :organization, else: :platform),
      state: state(definition, runs),
      published_at: if(definition.status == :published, do: definition.updated_at),
      # A row read before something changed keeps its button, so the write can say why not.
      offered?: not in_use? or seen != mark
    }
  end

  defp state(%{id: id}, %{id: id}), do: :in_use

  defp state(definition, runs),
    do: if(Resolver.newer?(definition, runs), do: :not_in_use_but_newer, else: :not_in_use)

  defp own(kind, key, actor, tenant) do
    @resources
    |> Map.fetch!(kind)
    |> Ash.Query.for_read(:read, %{}, actor: actor, tenant: tenant)
    |> Ash.Query.filter(status != :draft)
    |> Ash.Query.select(@fields)
    |> then(&if(key, do: Ash.Query.filter(&1, key == ^key), else: &1))
    |> Ash.read!(authorize?: true)
  end

  defp bindings(kind, tenant) do
    kind
    |> Binding.for_kind!(actor: SystemActor.process(), tenant: tenant)
    |> Map.new(&{&1.key, &1})
  end
end
