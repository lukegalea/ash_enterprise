defmodule AshEnterprise.Library.Calculations.VersionLink do
  @moduledoc """
  Whether the reader may read the version an offer names, looked up as them: `say: :href`,
  its page, or nil when they may not; `say: :note`, that in words, with what to do about it;
  `say: :label`, the link's text. An offer gives no right to its version, so the page says so
  instead of leaving a dead end.
  """

  use Ash.Resource.Calculation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Artifacts
  alias AshEnterprise.Explore.Labels
  alias AshVersions.Ref

  @impl true
  def load(_query, [say: :href], _context), do: [:type, :key, :version, :content_hash]
  def load(_query, _opts, _context), do: [:version_href]

  @impl true
  def calculate(offers, [say: :href], context), do: Enum.map(offers, &href(&1, context.actor))

  def calculate(offers, [say: say], context) do
    # A surface is read in a task, which has no locale of its own: the reader carries it.
    Gettext.with_locale(AshEnterpriseWeb.Gettext, Labels.locale(context.actor), fn ->
      Enum.map(offers, &say(say, &1.version_href))
    end)
  end

  defp href(offer, actor) do
    with {:ok, ref} <- Ref.new(offer.type, offer.key, offer.version, offer.content_hash),
         {:ok, record} <- Artifacts.resolve(ref, actor) do
      Artifacts.path(Artifacts.fetch(offer.type), record.id)
    else
      _unreadable_or_changed -> nil
    end
  end

  defp say(:label, nil), do: nil
  defp say(:label, _href), do: dgettext("library", "Open the version")

  defp say(:note, nil) do
    dgettext(
      "library",
      "You may not read this version, or it is no longer what was offered. An offer gives no right to it: ask whoever runs this organization's roles."
    )
  end

  defp say(:note, _href) do
    dgettext(
      "library",
      "You may read this version. What else you may do with it is up to your roles: an offer gives no right to it."
    )
  end
end
