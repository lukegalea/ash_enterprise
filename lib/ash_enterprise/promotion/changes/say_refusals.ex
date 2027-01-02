defmodule AshEnterprise.Promotion.Changes.SayRefusals do
  @moduledoc """
  Puts the package's refusals of a person's act into words
  (`AshEnterprise.Promotion.Refused`), for the page and the chat verbs alike.

  The refusals of the fragment's validations are there already, since they run with the
  action's own changes, before this one: of those the ones worth saying are kept. What fails
  later, as the act runs, is put into words as it is added: a slot somebody else switched in
  the meantime, or a record read before that.
  """

  use Ash.Resource.Change

  alias Ash.Error.Changes.StaleRecord
  alias AshEnterprise.Promotion.Refused

  @impl true
  def change(%{action: %{name: act}} = changeset, _opts, _context) do
    {refusals, others} =
      changeset.errors
      |> Enum.map(&in_words(&1, act))
      |> Enum.split_with(&is_struct(&1, Refused))

    %{changeset | errors: others ++ Refused.worth_saying(refusals)}
    |> Ash.Changeset.handle_errors(fn _changeset, error -> in_words(error, act) end)
  end

  defp in_words(%AshPromotion.Error{reason: reason}, act), do: Refused.for(reason, act)

  # The package's own reason for it (`AshPromotion.Changes.EpochGuard`).
  defp in_words(%StaleRecord{}, act),
    do: Refused.for({:unexpected_status, :slot, :epoch_changed}, act)

  defp in_words(error, _act), do: error
end
