defmodule AshEnterprise.Process.Changes.HoldRunningVersion do
  @moduledoc """
  Fills a new process `AshEnterprise.Process.Binding` from the one definition the caller names.

  The definition must be the tenant's own, published, and the latest under its key: the version
  an event starts today. Everything else on the row is read from it, never from the caller, so
  this cannot hold a tenant at a version it does not run.

  In a hook, so an actor the policies refuse is refused before anything is looked up.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Bpmn.Definition
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Process.Resolver

  @impl true
  def change(changeset, _opts, _context), do: Ash.Changeset.before_action(changeset, &hold/1)

  defp hold(changeset) do
    id = Ash.Changeset.get_argument(changeset, :definition_id)
    opts = [actor: SystemActor.process(), tenant: changeset.tenant]

    with {:ok, %{key: key}} <- Resolver.definition(:process, id, changeset.tenant),
         [%{id: ^id} = definition] <- Definition.latest_published!(key, opts) do
      Ash.Changeset.force_change_attributes(changeset, %{
        key: definition.key,
        target_id: definition.id,
        bound_version: definition.version
      })
    else
      _not_what_runs ->
        Ash.Changeset.add_error(changeset,
          field: :definition_id,
          message: "is not the latest published version of a process of this tenant"
        )
    end
  end
end
