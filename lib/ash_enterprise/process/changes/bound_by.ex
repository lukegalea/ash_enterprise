defmodule AshEnterprise.Process.Changes.BoundBy do
  @moduledoc """
  Writes who bound a `AshEnterprise.Process.Binding`, nobody included.

  `bind` is an upsert, and an upsert leaves a column alone when the caller did not name it. A
  release names nobody, so without this the row it overwrites would keep the person whose choice
  it replaced.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    by = Ash.Changeset.get_attribute(changeset, :bound_by_id)
    Ash.Changeset.force_change_attribute(changeset, :bound_by_id, by)
  end
end
