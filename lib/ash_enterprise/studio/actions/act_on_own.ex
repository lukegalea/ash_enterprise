defmodule AshEnterprise.Studio.Actions.ActOnOwn do
  @moduledoc """
  The studio's self-service moves (`Session.propose_goal_mine`, `approve_goal_mine`,
  `close_mine`; `Artifact.revise_mine`, `discard_mine`): one of the actor's own rows,
  through one named update.

      run {AshEnterprise.Studio.Actions.ActOnOwn, update: :close}

  The `Canonical.Task.complete_mine` shape (`AshEnterprise.Canonical.Actions.ActOnOwnTask`,
  ADR 0052): the row is found through the resource's `:mine` read **as the actor**
  (`authorize?: true`), which filters on `owner_id == actor`, so another person's row,
  whatever roles the actor holds, is "not found". Only then is the update run, with the
  actor named on the write (provenance and the audit entry are theirs), and not
  authorized again: the self-service declaration is the grant, bounded by the lookup.
  The update's own validations decide whether the move is allowed from the row's
  status. Every argument other than `record_id` that was given is the update's input;
  one left out (nil) leaves its attribute as it is.
  """

  use Ash.Resource.Actions.Implementation

  require Ash.Query

  @impl true
  def run(input, opts, context) do
    update = Keyword.fetch!(opts, :update)
    resource = input.resource
    ash_opts = context |> Ash.Context.to_opts() |> Keyword.take([:actor, :tenant, :tracer])
    id = input.arguments.record_id
    update_input = input.arguments |> Map.delete(:record_id) |> Map.reject(&is_nil(elem(&1, 1)))

    resource
    |> Ash.Query.for_read(:mine, %{}, ash_opts)
    |> Ash.Query.filter(id == ^id)
    |> Ash.read_one(Keyword.put(ash_opts, :authorize?, true))
    |> case do
      {:ok, %{__struct__: ^resource} = record} ->
        record
        |> Ash.Changeset.for_update(update, update_input, ash_opts)
        |> Ash.update(Keyword.put(ash_opts, :authorize?, false))

      {:ok, nil} ->
        {:error, Ash.Error.Query.NotFound.exception(resource: resource, primary_key: id)}

      {:error, error} ->
        {:error, error}
    end
  end
end
