defmodule AshEnterprise.Promotion.Changes.SayRefusals do
  @moduledoc """
  Puts the package's refusals of a person's act into words
  (`AshEnterprise.Promotion.Refused`), for the page and the chat verbs alike.

  The refusals come from the fragment's validations, which run with the action's own
  changes, before this one.
  """

  use Ash.Resource.Change

  alias AshEnterprise.Promotion.Refused

  @impl true
  def change(changeset, _opts, _context),
    do: %{changeset | errors: Enum.map(changeset.errors, &in_words/1)}

  defp in_words(%AshPromotion.Error{reason: reason}), do: Refused.for(reason)
  defp in_words(error), do: error
end
