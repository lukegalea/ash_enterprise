defmodule AshEnterprise.Process.Changes.BindAfresh do
  @moduledoc """
  Writes who a caller of `AshEnterprise.Process.Binding.bind` leaves unsaid as unsaid.

  `bind` is an upsert, and an upsert leaves a column alone when the caller did not name it. A
  release names nobody, so without this the row it overwrites would keep the person whose
  choice it replaced.

  What a copy was forked from is different: it is about the organization's copy, not about who
  binds it, and the catalogue works out from it how far that copy is behind the platform. So it
  stays when the row goes on to another version of the organization's own, and is cleared when
  the row names a platform version, which is no fork.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    changeset
    |> Ash.Changeset.force_change_attribute(
      :bound_by_id,
      Ash.Changeset.get_attribute(changeset, :bound_by_id)
    )
    |> origin(Ash.Changeset.get_attribute(changeset, :source))
  end

  defp origin(changeset, :platform),
    do: Ash.Changeset.force_change_attribute(changeset, :forked_from_version, nil)

  defp origin(changeset, _own), do: changeset
end
