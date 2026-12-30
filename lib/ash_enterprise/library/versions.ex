defmodule AshEnterprise.Library.Versions do
  @moduledoc """
  The Library's lookup (`AshPlatform.Library.Resolver`): the version a reference names, found
  in the artifact registry (`AshEnterprise.Artifacts`) as the person acting (ADR 0100).

  Only a version that was found, whose stored content hash is the one named, and that is
  published counts. A draft can still be edited, and a retired version is one its owner has
  stopped. One that is missing, unreadable, ambiguous or unverified, or a read that failed, is
  an error and never a version.

  The registry reads in the actor's own tenant, whatever tenant the act names, so an act that
  names another is refused.

  ## Which types

  Decisions only. A decision uses nothing else: the compiler refuses a table that imports
  another. What the registry lists for one is its inputs, which its caller supplies, so they
  are left out. Anything else listed is passed on, pinned or not, and an unpinned one refuses
  the act. `refusal/1` says why each other type cannot be offered.
  """

  @behaviour AshPlatform.Library.Resolver

  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Artifacts
  alias AshVersions.{Artifact, Ref}

  @offerable ["decision"]

  @doc "The types whose versions may be offered."
  @spec offerable_types() :: [String.t()]
  def offerable_types, do: @offerable

  @doc "Why a version of `type` cannot be offered, in the reader's language, or `nil` when it can."
  @spec refusal(String.t()) :: String.t() | nil
  def refusal(type) when type in @offerable, do: nil

  def refusal("agent") do
    dgettext(
      "errors",
      "an agent version cannot be offered yet: the tools and the model profile it uses have no version to pin"
    )
  end

  def refusal("surface") do
    dgettext(
      "errors",
      "a saved surface cannot be offered: it has no version, and it can be deleted"
    )
  end

  def refusal(type) do
    case Artifacts.fetch(type) do
      nil ->
        dgettext("errors", "%{type} is not a type of version kept here", type: type)

      entry ->
        dgettext("errors", "only decisions can be offered so far, not a version of type %{type}",
          type: Artifacts.translate(entry.label)
        )
    end
  end

  @impl true
  def resolve(ref, opts) do
    actor = opts[:actor]

    with :ok <- offerable(ref.type),
         :ok <- own_tenant(opts[:tenant], actor),
         {:ok, exact} <- Ref.new(ref.type, ref.key, ref.version, ref.content_hash),
         %Artifact{} = entry <- Artifacts.fetch(ref.type),
         {:ok, record} <- find(exact, actor),
         {_state, :current} <- Artifacts.lifecycle(entry, record) do
      {:ok,
       %{
         content_hash: Map.fetch!(record, entry.content_hash),
         dependencies: dependencies(entry, record, actor)
       }}
    else
      {:changed, content_hash} -> {:ok, %{content_hash: content_hash, dependencies: nil}}
      {:error, reason} -> {:error, reason}
      not_found -> {:error, not_found}
    end
  end

  defp offerable(type), do: if(type in @offerable, do: :ok, else: {:error, :not_offered})

  defp own_tenant(tenant, actor) do
    if is_binary(tenant) and tenant == Artifacts.tenant(actor),
      do: :ok,
      else: {:error, :other_tenant}
  end

  # A version that is there with other content is answered with the hash it has now, so the
  # refusal says it changed rather than that it was not found.
  defp find(exact, actor) do
    case Artifacts.resolve(exact, actor) do
      :content_mismatch -> changed(exact, actor)
      found_or_not -> found_or_not
    end
  end

  defp changed(exact, actor) do
    case Artifacts.resolve(%{exact | content_hash: nil}, actor) do
      {:unverified, %{content_hash: now}} when is_binary(now) and now != exact.content_hash ->
        {:changed, now}

      _gone ->
        :content_mismatch
    end
  end

  # `nil` when it cannot be told, which refuses the act: not known is not none.
  defp dependencies(entry, %{graph: %{} = graph} = record, actor) when not is_struct(graph) do
    case Artifacts.dependencies(entry, record, actor) do
      {:ok, listed} -> for %{reference: used} <- listed, not input?(used), do: named(used)
      _undeclared_or_failed -> nil
    end
  end

  defp dependencies(_entry, _never_compiled, _actor), do: nil

  defp input?({:input, _name}), do: true
  defp input?(_reference), do: false

  defp named(%Ref{} = ref), do: Map.from_struct(ref)
  defp named({type, key}), do: %{type: type, key: key, version: nil, content_hash: nil}
end
