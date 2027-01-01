defmodule AshEnterprise.Process.Changes.BindAfresh do
  @moduledoc """
  Writes what a caller of `AshEnterprise.Process.Binding.bind` leaves unsaid as unsaid.

  `bind` is an upsert, and an upsert leaves a column alone when the caller did not name it. A
  release names nobody and no version the copy was forked from, so without this the row it
  overwrites would keep the person whose choice it replaced, and the origin of a copy it no
  longer names.
  """

  use Ash.Resource.Change

  @fields [:bound_by_id, :forked_from_version]

  @impl true
  def change(changeset, _opts, _context) do
    said = Map.new(@fields, &{&1, Ash.Changeset.get_attribute(changeset, &1)})
    Ash.Changeset.force_change_attributes(changeset, said)
  end
end
