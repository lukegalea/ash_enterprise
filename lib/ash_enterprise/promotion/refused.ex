defmodule AshEnterprise.Promotion.Refused do
  @moduledoc """
  A slot refused an act, in words for the person who asked.

  `AshPromotion.Error` carries the refusal as a tuple and its message is that tuple
  inspected. This carries the same `reason` with a sentence, where each reader looks for one:

    * a page shows `message`, in the reader's language (the `errors` gettext domain);
    * a chat verb's request that is refused as it is made keeps `message` with the row, and
      one that is refused as it runs keeps the `reason` of the `AshAgent.BusinessError` in
      `error`, whose `code` is the refusal's tag.

  `AshEnterprise.Promotion.Changes.SayRefusals` puts it in place of the package's. An act
  checks everything and so can be refused for several reasons: `worth_saying/1` keeps the
  ones the person can act on, each once.
  """

  # GAP: a refusal the package says in words (lukegalea/ash_promotion#23)
  use Splode.Error, fields: [:reason, :message, :error], class: :invalid
  use Gettext, backend: AshEnterpriseWeb.Gettext

  @no_words dgettext_noop("errors", "The slot refused this.")

  @impl true
  def message(%{message: message}), do: message

  @doc "The refusal of `act` for a reason `AshPromotion` gives."
  @spec for(term(), atom()) :: Exception.t()
  def for(reason, act) do
    words = if moved?(reason, act), do: words(:moved), else: words(reason)

    exception(
      reason: reason,
      message: words,
      error: AshAgent.BusinessError.exception(code: code(reason), reason: words)
    )
  end

  # What the slot says about the candidate a promotion named, the most telling first.
  @about_candidate [:not_found, :candidate_not_in_slot, :unexpected_status]
  # What the slot says about that candidate's shadow run and proposal: nothing to act on
  # while the candidate itself is refused.
  @about_its_run [:gate, :no_shadow_run, :not_approved, :stale, :refused]

  @doc """
  The refusals of one act that are worth saying: one about the candidate, and what the shadow
  run or the proposal lacks only when the candidate is the slot's own, in shadow. Each
  sentence once, and the one for a reason without words only when it is alone.
  """
  @spec worth_saying([Exception.t()]) :: [Exception.t()]
  def worth_saying(refusals) do
    refusals = Enum.uniq_by(refusals, & &1.message)
    kinds = Enum.map(refusals, &kind/1)
    said = Enum.find(@about_candidate, &(&1 in kinds))
    hidden = if said, do: (@about_candidate -- [said]) ++ @about_its_run, else: [:refused]

    case Enum.reject(refusals, &(kind(&1) in hidden)) do
      [] -> refusals
      kept -> kept
    end
  end

  defp kind(%{reason: %{class: :invalid}}), do: :not_found
  defp kind(%{message: @no_words}), do: :refused
  defp kind(%{reason: reason}) when is_tuple(reason), do: elem(reason, 0)
  defp kind(%{reason: reason}), do: reason

  @doc "The package's reason for a failed act, as `AshPromotion.Error.from/1` gives it."
  @spec reason(term()) :: term() | nil
  def reason(%__MODULE__{reason: reason}), do: reason
  def reason(%{errors: errors}) when is_list(errors), do: Enum.find_value(errors, &reason/1)
  def reason(_error), do: nil

  # The record the person acted on is behind the stored one. Only a promotion names a
  # candidate, so for the other acts a candidate in another state says the same.
  defp moved?({:unexpected_status, :slot, :epoch_changed}, _act), do: true
  defp moved?({:unexpected_status, :candidate, _status}, act), do: act != :promote
  defp moved?(_reason, _act), do: false

  defp code(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp code(reason) when is_tuple(reason), do: reason |> elem(0) |> code()
  defp code(_reason), do: "refused"

  defp words({:in_flight, _references}) do
    dgettext_noop(
      "errors",
      "Nothing was released: what this slot served before is still in use. Try again in a few minutes."
    )
  end

  defp words({:old_unreleased, _candidate}) do
    dgettext_noop(
      "errors",
      "This slot still keeps what it served before its last switch. Purge that first, then promote."
    )
  end

  defp words({:unexpected_status, :slot, :no_retired}) do
    dgettext_noop("errors", "This slot keeps nothing from before its last switch.")
  end

  defp words({:document_not_kept, _path, _recorded, _found}) do
    dgettext_noop(
      "errors",
      "The document this slot served before is not kept as it was served, so the slot cannot go back to it."
    )
  end

  defp words({:retired_released, _candidate}) do
    dgettext_noop(
      "errors",
      "What this slot served before was purged, so it cannot go back to it."
    )
  end

  defp words(:moved) do
    dgettext_noop(
      "errors",
      "This slot has changed since you looked at it. Look at it again before you decide."
    )
  end

  defp words({:unexpected_status, _what, _status}) do
    dgettext_noop("errors", "This slot has no candidate in shadow to promote.")
  end

  defp words({:candidate_not_in_slot, _candidate}) do
    dgettext_noop("errors", "This candidate belongs to another slot.")
  end

  defp words({:not_approved, _disposition}) do
    dgettext_noop("errors", "The candidate's proposal is not approved.")
  end

  defp words({tag, _detail}) when tag in [:gate, :no_shadow_run] do
    dgettext_noop("errors", "The candidate has no shadow run that passed its gate.")
  end

  defp words({:stale, _what}) do
    dgettext_noop(
      "errors",
      "What the shadow run measured has changed since. Run the candidate in shadow again."
    )
  end

  # No candidate was named, or one that is not there.
  defp words(%{class: :invalid}),
    do: dgettext_noop("errors", "No candidate of this slot was named to promote.")

  defp words(_reason), do: @no_words
end
