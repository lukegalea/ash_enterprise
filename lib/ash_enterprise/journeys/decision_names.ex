defmodule AshEnterprise.Journeys.DecisionNames do
  @moduledoc """
  The accessible names of the decision pages' controls, per locale, for the DOM
  anchors of `AshEnterprise.Journeys.Decisions` (`decision_anchors.json`). Each is
  what the page itself renders: a word it translates is translated through the same
  catalogue, and a word it writes in English stays in English in every locale.
  """

  @backend AshEnterpriseWeb.Gettext

  @doc "The accessible name of `key` in `locale`, or `nil` to use the manifest's `names`."
  @spec name(String.t(), String.t()) :: String.t() | nil
  def name(key, locale), do: Gettext.with_locale(@backend, locale, fn -> resolve(key) end)

  defp resolve("try_it"), do: Gettext.dgettext(@backend, "default", "Try it")
  defp resolve("open_editor"), do: Gettext.dgettext(@backend, "default", "Open editor")
  defp resolve("trial_try_it"), do: decisions("Try it")
  defp resolve("result"), do: decisions("Result")

  defp resolve("published_version"),
    do: decisions("v%{version} (%{status})", version: 1, status: decisions("published"))

  # The catalogue's row for the organization's own decision, cell by cell.
  defp resolve("own_row"),
    do:
      Enum.join(
        [
          "access_request.risk v1",
          Gettext.dgettext(@backend, "default", "published"),
          Gettext.dgettext(@backend, "default", "customized"),
          Gettext.dgettext(@backend, "default", "Try it"),
          Gettext.dgettext(@backend, "default", "Open editor")
        ],
        " "
      )

  defp resolve(_other), do: nil

  defp decisions(msgid, bindings \\ %{}),
    do: Gettext.dgettext(@backend, "ash_decisions", msgid, bindings)
end
