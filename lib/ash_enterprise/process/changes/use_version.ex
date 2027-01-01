defmodule AshEnterprise.Process.Changes.UseVersion do
  @moduledoc """
  Fills a `AshEnterprise.Process.Binding` from the one version a person chose.

  The caller names a definition and says what they saw in use. The key, the version and whose
  it is are read from the definition; who chose it and when are the actor and now.

  Under the lock every audited write in the tenant takes, so two people who choose at the same
  moment are answered one after the other:

    * the version already in use by a Binding is answered with that Binding, and nothing is
      written: a second click is not a second change;
    * something else in use than the person saw refuses, because what they confirmed was
      worked out from it;
    * a version that is not published, or belongs to another tenant, refuses.

  In a hook, so an actor the policies refuse is refused before anything is looked up. The words
  are for the person who reads them on the page, in their language.
  """

  use Ash.Resource.Change
  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Audit.LockOrder
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Process.{Binding, Resolver, Version}

  @impl true
  def change(changeset, _opts, context),
    do: Ash.Changeset.before_action(changeset, &choose(&1, context.actor))

  defp choose(%{tenant: nil} = changeset, _actor) do
    Ash.Changeset.add_error(changeset,
      field: :definition_id,
      message: dgettext("default", "Choosing a version needs a tenant.")
    )
  end

  defp choose(%{tenant: tenant} = changeset, actor) do
    :ok = LockOrder.audit_lock!(tenant)

    kind = Ash.Changeset.get_argument(changeset, :kind)
    id = Ash.Changeset.get_argument(changeset, :definition_id)

    with {:ok, definition} <- definition(kind, id, tenant),
         binding = binding(kind, definition.key, tenant),
         :ok <- unchanged(changeset, binding, definition, tenant),
         :ok <- published(definition) do
      Ash.Changeset.force_change_attributes(changeset, %{
        key: definition.key,
        source: source(definition, tenant),
        target_id: definition.id,
        bound_version: definition.version,
        forked_from_version: forked_from(binding, definition, tenant),
        bound_at: DateTime.utc_now(),
        bound_by_id: person(actor)
      })
    else
      {:in_use, binding} ->
        Ash.Changeset.set_result(changeset, {:ok, binding})

      {:error, message} ->
        Ash.Changeset.add_error(changeset, field: :definition_id, message: message)
    end
  end

  defp definition(kind, id, tenant) do
    case Resolver.definition(kind, id, tenant) do
      {:ok, definition} -> {:ok, definition}
      {:error, _not_found} -> {:error, dgettext("default", "There is no such version here.")}
    end
  end

  defp unchanged(_changeset, %Binding{target_id: id} = binding, %{id: id}, _tenant),
    do: {:in_use, binding}

  defp unchanged(changeset, binding, definition, tenant) do
    kind = Ash.Changeset.get_argument(changeset, :kind)
    runs = Resolver.runs(kind, definition.key, tenant)

    if Ash.Changeset.get_argument(changeset, :seen) == Version.mark(binding, runs),
      do: :ok,
      else:
        {:error,
         dgettext(
           "default",
           "The version in use changed since you opened this page. Reload it, look at what is in use now, and choose again."
         )}
  end

  defp published(%{status: :published}), do: :ok

  defp published(%{version: version}) do
    {:error,
     dgettext("default", "Version %{version} is not published, so it cannot be used.",
       version: version
     )}
  end

  defp binding(kind, key, tenant) do
    Binding.by_key!(kind, key,
      actor: SystemActor.process(),
      tenant: tenant,
      not_found_error?: false
    )
  end

  defp source(%{organization_id: tenant}, tenant), do: :tenant
  defp source(_platforms, _tenant), do: :platform

  # Where the tenant's copy came from stays true of its next version. Nothing says it of a
  # first one, and a platform version is no fork.
  defp forked_from(
         %Binding{source: :tenant, forked_from_version: from},
         %{organization_id: tenant},
         tenant
       ),
       do: from

  defp forked_from(_binding, _definition, _tenant), do: nil

  defp person(%User{id: id}), do: id
  defp person(_machinery), do: nil
end
