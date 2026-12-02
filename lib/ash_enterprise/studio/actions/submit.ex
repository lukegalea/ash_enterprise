defmodule AshEnterprise.Studio.Actions.Submit do
  @moduledoc """
  `Proposal.submit_mine`: puts drafts of one of the actor's own sessions to a reviewer.

  The session is found through `Session.mine` and every artifact through `Artifact.mine`,
  **as the actor**, so a session or artifact that is not theirs is "not found". The
  session must be `active` and every named artifact a `draft` of it. Then, in the
  action's transaction, the proposal is written (the fragment's `submit`, with the actor
  named on it: `submitted_by_id`), each artifact moves to `proposed` and the session to
  `proposed`. Those writes are not authorized again: the self-service declaration is the
  grant, bounded by the lookups (ADR 0052, as `ActOnOwn`).
  """

  use Ash.Resource.Actions.Implementation

  require Ash.Query

  alias AshEnterprise.Studio.{Artifact, Proposal, Session}

  @impl true
  def run(input, _opts, context) do
    ash_opts = context |> Ash.Context.to_opts() |> Keyword.take([:actor, :tenant, :tracer])
    args = input.arguments
    ids = Enum.uniq(args.artifact_ids)

    with {:ok, session} <- own_session(args.session_id, ash_opts),
         :ok <- active(session),
         {:ok, artifacts} <- own_drafts(session, ids, ash_opts),
         {:ok, proposal} <- write(session, artifacts, args, ash_opts) do
      {:ok, proposal}
    end
  end

  defp own_session(id, opts) do
    Session
    |> Ash.Query.for_read(:mine, %{}, opts)
    |> Ash.Query.filter(id == ^id)
    |> Ash.read_one(Keyword.put(opts, :authorize?, true))
    |> case do
      {:ok, %Session{} = session} ->
        {:ok, session}

      {:ok, nil} ->
        {:error, Ash.Error.Query.NotFound.exception(resource: Session, primary_key: id)}

      {:error, error} ->
        {:error, error}
    end
  end

  defp active(%Session{status: :active}), do: :ok

  defp active(%Session{status: status}),
    do: invalid(:session_id, "the session is #{status}; only an active session proposes")

  defp own_drafts(_session, [], _opts), do: invalid(:artifact_ids, "name at least one artifact")

  defp own_drafts(session, ids, opts) do
    Artifact
    |> Ash.Query.for_read(:mine, %{}, opts)
    |> Ash.Query.filter(id in ^ids and session_id == ^session.id and status == :draft)
    |> Ash.read(Keyword.put(opts, :authorize?, true))
    |> case do
      {:ok, artifacts} when length(artifacts) == length(ids) ->
        {:ok, artifacts}

      {:ok, _fewer} ->
        invalid(:artifact_ids, "every artifact must be a draft of this session")

      {:error, error} ->
        {:error, error}
    end
  end

  defp write(session, artifacts, args, opts) do
    unauthorized = Keyword.put(opts, :authorize?, false)

    with {:ok, proposal} <-
           Proposal
           |> Ash.Changeset.for_create(
             :submit,
             %{
               session_id: session.id,
               title: args.title,
               summary: Map.get(args, :summary),
               artifact_ids: Enum.map(artifacts, & &1.id)
             },
             opts
           )
           |> Ash.create(unauthorized),
         :ok <- each_update(artifacts, :mark_proposed, opts, unauthorized),
         {:ok, _session} <-
           session
           |> Ash.Changeset.for_update(:mark_proposed, %{}, opts)
           |> Ash.update(unauthorized) do
      {:ok, proposal}
    end
  end

  defp each_update(records, action, opts, unauthorized) do
    Enum.reduce_while(records, :ok, fn record, :ok ->
      case record |> Ash.Changeset.for_update(action, %{}, opts) |> Ash.update(unauthorized) do
        {:ok, _} -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp invalid(field, message),
    do: {:error, Ash.Error.Changes.InvalidArgument.exception(field: field, message: message)}
end
