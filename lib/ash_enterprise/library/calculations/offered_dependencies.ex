defmodule AshEnterprise.Library.Calculations.OfferedDependencies do
  @moduledoc """
  Which of an offer's dependencies are themselves on offer: those of `dependencies` that an
  available offer the reader may read names exactly.
  """

  use Ash.Resource.Calculation

  alias AshEnterprise.Library

  @parts [:type, :key, :version, :content_hash]

  @impl true
  def load(_query, _opts, _context), do: [:dependencies]

  @impl true
  def calculate(offers, _opts, context) do
    with {:ok, offered} <- offered(Enum.flat_map(offers, & &1.dependencies), context) do
      {:ok,
       Enum.map(offers, fn offer ->
         Enum.filter(offer.dependencies, &MapSet.member?(offered, exact(&1)))
       end)}
    end
  end

  defp offered([], _context), do: {:ok, MapSet.new()}

  defp offered(dependencies, context) do
    hashes = dependencies |> Enum.map(& &1["content_hash"]) |> Enum.uniq()

    with {:ok, offers} <-
           Library.list_available_offers(
             query: [filter: [content_hash: [in: hashes]]],
             scope: context
           ) do
      {:ok, MapSet.new(offers, &Map.take(&1, @parts))}
    end
  end

  # A stored reference has string keys.
  defp exact(dependency), do: Map.new(@parts, &{&1, dependency[Atom.to_string(&1)]})
end
