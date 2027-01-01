defmodule AshEnterprise.Lineage.Focus.Read do
  @moduledoc false

  use Ash.Resource.ManualRead

  alias AshEnterprise.Lineage.Focus

  # The key asked for, as it is, when it parses; nothing else.
  @impl true
  def read(query, _data_layer_query, _opts, _context) do
    case Ash.Filter.fetch_simple_equality_predicate(query.filter, :id) do
      {:ok, key} when is_binary(key) ->
        if Focus.parse(key), do: {:ok, [%Focus{id: key}]}, else: {:ok, []}

      _no_key ->
        {:ok, []}
    end
  end
end
