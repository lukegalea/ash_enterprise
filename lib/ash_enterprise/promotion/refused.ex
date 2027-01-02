defmodule AshEnterprise.Promotion.Refused do
  @moduledoc """
  A slot refused an act, in words for the person who asked.

  `AshPromotion.Error` carries the refusal as a tuple and its message is that tuple
  inspected. This carries the same `reason` with a sentence, where each reader looks for one:

    * a page shows `message`, in the reader's language (the `errors` gettext domain);
    * a chat verb's request that is refused as it is made keeps `message` with the row, and
      one that is refused as it runs keeps the `reason` of the `AshAgent.BusinessError` in
      `error`, whose `code` is the refusal's tag.

  `AshEnterprise.Promotion.Changes.SayRefusals` puts it in place of the package's.
  """

  # GAP: a refusal the package says in words (lukegalea/ash_promotion#23)
  use Splode.Error, fields: [:reason, :message, :error], class: :invalid
  use Gettext, backend: AshEnterpriseWeb.Gettext

  @impl true
  def message(%{message: message}), do: message

  @doc "The refusal for a reason `AshPromotion` gives."
  @spec for(term()) :: Exception.t()
  def for(reason) do
    words = words(reason)

    exception(
      reason: reason,
      message: words,
      error: AshAgent.BusinessError.exception(code: code(reason), reason: words)
    )
  end

  @doc "The package's reason for a failed act, as `AshPromotion.Error.from/1` gives it."
  @spec reason(term()) :: term() | nil
  def reason(%__MODULE__{reason: reason}), do: reason
  def reason(%{errors: errors}) when is_list(errors), do: Enum.find_value(errors, &reason/1)
  def reason(_error), do: nil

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

  defp words(_reason), do: dgettext_noop("errors", "The slot refused this. Nothing was changed.")
end
