defmodule AshEnterprise.Process.Calculations.WhoseVersion do
  @moduledoc """
  A version and whose it is, in the reader's language, for a sentence that names one
  (`AshEnterprise.Process.Version`). An organization counts its own versions from 1 and the
  platform counts its own, so a number alone may be either's.
  """

  use Ash.Resource.Calculation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  @impl true
  def load(_query, _opts, _context), do: [:source, :version]

  @impl true
  def calculate(versions, _opts, _context), do: Enum.map(versions, &words/1)

  defp words(%{source: :platform, version: version}),
    do: dgettext("default", "the platform's version %{version}", version: version)

  defp words(%{source: :organization, version: version}),
    do: dgettext("default", "your organization's version %{version}", version: version)
end
