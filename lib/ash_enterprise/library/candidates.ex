defmodule AshEnterprise.Library.Candidates do
  @moduledoc """
  Supplies the rows of the nominate page to the simple data layer, for the person asking and
  in their language: `of: :versions`, the published versions of the types that may be offered,
  from the newest 200 of each; `of: :other_types`, the types that may not, with the reason.

  Where the versions cannot be read the read fails. An empty list would say there are none.
  """

  use Ash.Resource.Preparation

  alias AshEnterprise.Artifacts
  alias AshEnterprise.Explore.Labels
  alias AshEnterprise.Library.{Candidate, Grants, Nomination, Versions}

  @newest 200

  @impl true
  def prepare(query, opts, %{actor: actor}),
    do: Ash.Query.before_action(query, &supply(&1, opts[:of], actor))

  defp supply(query, of, actor) do
    # A surface is read in a task, which has no locale of its own: the reader carries it.
    rows =
      Gettext.with_locale(AshEnterpriseWeb.Gettext, Labels.locale(actor), fn ->
        rows(of, actor)
      end)

    case rows do
      {:ok, rows} -> Ash.DataLayer.Simple.set_data(query, rows)
      {:error, error} -> Ash.Query.add_error(query, error)
    end
  end

  defp rows(:versions, actor) do
    may? = Grants.any?(actor, Nomination, :create)

    Enum.reduce_while(Versions.offerable_types(), {:ok, []}, fn type, {:ok, rows} ->
      entry = Artifacts.fetch(type)

      case Artifacts.list(entry, actor, @newest) do
        {:ok, records} -> {:cont, {:ok, rows ++ published(entry, records, may?)}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp rows(:other_types, _actor) do
    {:ok,
     for entry <- Artifacts.all(), why_not = Versions.refusal(to_string(entry.type)) do
       %Candidate{
         id: to_string(entry.type),
         type_label: Artifacts.translate(entry.label),
         why_not: why_not
       }
     end}
  end

  defp published(entry, records, may?) do
    for record <- records,
        {_state, :current} <- [Artifacts.lifecycle(entry, record)],
        {:ok, ref} <- [Artifacts.ref(entry, record)] do
      %Candidate{
        id: "#{entry.type}/#{record.id}",
        type_label: Artifacts.translate(entry.label),
        key: ref.key,
        version: ref.version,
        content_hash: ref.content_hash,
        published_at: published_at(record),
        nominatable: may?
      }
    end
  end

  # An agent version says when it was published and keeps no `updated_at`; a decision, once
  # published, is not updated again.
  defp published_at(%{published_at: at}), do: at
  defp published_at(%{updated_at: at}), do: at
end
