defmodule AshEnterprise.Promotion.Changes.KeepDocument do
  @moduledoc """
  Puts a document's exact text on the candidate whose artifact names only its path
  (`AshEnterprise.Promotion.Candidate`'s `:keep_document`).

  Only the text the candidate already recorded the digest of is accepted, so what the artifact
  names does not change: the row gains the bytes behind its `content_hash`.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Promotion.DmnDecoder

  @impl true
  def change(changeset, _opts, _context) do
    xml = Ash.Changeset.get_argument(changeset, :xml)
    artifact = changeset.data.artifact || %{}

    if is_binary(xml) and DmnDecoder.digest(xml) == artifact["content_hash"] do
      locator = Map.put(artifact["locator"] || %{}, "xml", xml)

      Ash.Changeset.force_change_attribute(changeset, :artifact, %{
        artifact
        | "locator" => locator
      })
    else
      Ash.Changeset.add_error(changeset,
        field: :xml,
        message: "is not the document this candidate recorded the digest of"
      )
    end
  end
end
