defmodule AshEnterprise.Library.NominateCandidate do
  @moduledoc """
  `Candidate.nominate`: reads the version the row id names (`"<type>/<id>"`) as the person
  asking, and nominates exactly that version as them. A refusal comes back as it is, so the
  page shows it.
  """

  use Ash.Resource.Actions.Implementation

  alias AshEnterprise.{Artifacts, Library}
  alias AshEnterprise.Security.ActorContext

  @impl true
  def run(input, _opts, context) do
    actor = context.actor
    said = Map.take(input.arguments, [:purpose, :positive_case, :negative_case])

    with [type, id] <- String.split(input.arguments.record_id, "/", parts: 2),
         %{} = entry <- Artifacts.fetch(type),
         {:ok, record} <- Artifacts.get(entry, id, actor),
         {:ok, ref} <- Artifacts.ref(entry, record),
         {:ok, _nomination} <-
           ref
           |> Map.from_struct()
           |> Map.merge(said)
           |> Library.nominate(actor: actor, tenant: ActorContext.tenant(actor)) do
      :ok
    else
      {:error, %{} = error} -> {:error, error}
      _no_such_version -> {:error, "no version you can read has this address"}
    end
  end
end
