defmodule AshEnterprise.Library.Calculations.Uses do
  @moduledoc """
  What an offered version uses, one line for each dependency, saying which are themselves on
  offer (`AshEnterprise.Library.Calculations.OfferedDependencies`); nil when it uses nothing.
  """

  use Ash.Resource.Calculation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Explore.Labels

  @impl true
  def load(_query, _opts, _context), do: [:dependencies, :offered_dependencies]

  @impl true
  def calculate(offers, _opts, context) do
    # A surface is read in a task, which has no locale of its own: the reader carries it.
    Gettext.with_locale(AshEnterpriseWeb.Gettext, Labels.locale(context.actor), fn ->
      Enum.map(offers, fn
        %{dependencies: []} -> nil
        offer -> Enum.map_join(offer.dependencies, "\n", &line(&1, offer.offered_dependencies))
      end)
    end)
  end

  # A tool or a model profile has its fingerprint for a version, and is never offered itself.
  defp line(%{"version" => same, "content_hash" => same, "key" => key}, _offered) do
    dgettext("library", "%{key}, fingerprint %{start}",
      key: key,
      start: String.slice(same, 0, 12)
    )
  end

  defp line(dependency, offered) do
    said = [key: dependency["key"], version: dependency["version"]]

    if dependency in offered,
      do: dgettext("library", "%{key}, version %{version}: also on offer", said),
      else: dgettext("library", "%{key}, version %{version}: not on offer itself", said)
  end
end
