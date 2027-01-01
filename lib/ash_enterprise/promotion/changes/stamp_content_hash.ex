defmodule AshEnterprise.Promotion.Changes.StampContentHash do
  @moduledoc """
  Stamps the candidate's `content_hash` from the artifact map at propose: the
  artifact registry names a version's content digest by attribute, and the
  candidate's digest lives inside the `artifact` map.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _ctx) do
    case Ash.Changeset.get_argument(changeset, :artifact)["content_hash"] do
      nil -> changeset
      hash -> Ash.Changeset.force_change_attribute(changeset, :content_hash, hash)
    end
  end
end
