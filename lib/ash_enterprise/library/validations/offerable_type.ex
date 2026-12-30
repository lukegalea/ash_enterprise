defmodule AshEnterprise.Library.Validations.OfferableType do
  @moduledoc """
  Refuses a type the Library does not offer, and says why
  (`AshEnterprise.Library.Versions.refusal/1`). Without it such a version would only be "not
  found", which reads as if it did not exist.
  """

  use Ash.Resource.Validation

  alias AshEnterprise.Library.Versions

  @impl true
  def validate(changeset, _opts, _context) do
    with type when is_binary(type) <- Ash.Changeset.get_attribute(changeset, :type),
         message when is_binary(message) <- Versions.refusal(type) do
      {:error, field: :type, message: message}
    else
      # No type at all is refused as a required field.
      _offerable -> :ok
    end
  end
end
