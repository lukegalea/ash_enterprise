defmodule AshEnterprise.Promotion.Validations.PurgeIsAskedFor do
  @moduledoc """
  A slot's retired candidate is released only because a person asked, through `purge_now`.

  The package's purge sweep runs every ten minutes and would release the candidate as soon as
  nothing used it, and with it the way back. This refuses every `:purge` of a slot that
  `purge_now` did not ask for (`for_person/1`), whoever or whatever calls it. The sweep takes
  the refusal as it takes any other: it reports it and the job succeeds.
  """

  # GAP: a host cannot switch the package's purge sweep off
  # (https://github.com/lukegalea/ash_promotion/issues/16).

  use Ash.Resource.Validation

  @mark :purge_asked_for?

  @doc "The slot, marked as one whose purge a person asked for."
  @spec for_person(Ash.Resource.record()) :: Ash.Resource.record()
  def for_person(slot), do: Ash.Resource.put_metadata(slot, @mark, true)

  @impl true
  def validate(changeset, _opts, _context) do
    if Ash.Resource.get_metadata(changeset.data, @mark) == true,
      do: :ok,
      else: {:error, AshPromotion.Error.exception(reason: :kept_until_a_person_purges)}
  end
end
