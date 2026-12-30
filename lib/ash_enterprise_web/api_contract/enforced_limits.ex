defmodule AshEnterpriseWeb.ApiContract.EnforcedLimits do
  @moduledoc """
  Limits on a request that the server enforced before the API document stated them.

  Stating such a limit refuses no request that worked, so
  `AshEnterpriseWeb.ApiContract.Diff` does not call it breaking. The document alone
  cannot show that a limit is an old one, so nothing here is inferred: each entry was
  reviewed, and `AshEnterpriseWeb.ApiContractEnforcedLimitsTest` sends a value at the limit
  and one past it for every entry.

  An entry names the element, by the id `Diff` gives it, and the exact limit. A
  different limit on the same element is still breaking.
  """

  @business_unit "property:post /api/json/business_units.requestBody.content.application/vnd.api+json.schema.data.attributes."
  @team "property:post /api/json/teams.requestBody.content.application/vnd.api+json.schema.data.attributes."

  # Each is the attribute's own `max_length` constraint in `AshEnterprise.Accounts`.
  @limits %{
    (@business_unit <> "name") => %{"maxLength" => 160},
    (@business_unit <> "cost_center") => %{"maxLength" => 100},
    (@business_unit <> "division_name") => %{"maxLength" => 100},
    (@team <> "name") => %{"maxLength" => 160},
    (@team <> "description") => %{"maxLength" => 2000}
  }

  @doc "The reviewed limits, by element id."
  @spec all() :: %{String.t() => map()}
  def all, do: @limits

  @doc "Whether `new` is `old` with this element's reviewed limit stated, and nothing else."
  @spec documents?(String.t(), map(), map()) :: boolean()
  def documents?(element, old, new) do
    case @limits do
      %{^element => limit} -> new != old and new == state(old, limit)
      _ -> false
    end
  end

  # On a nullable value the document states the limit on the option that is not `null`. A
  # limit `old` already stated stays as it was, so replacing one is a change like any other.
  defp state(%{"anyOf" => options} = shape, limit) when is_list(options) do
    options =
      Enum.map(options, fn
        %{"type" => "null"} = null -> null
        option -> Map.merge(limit, option)
      end)

    %{shape | "anyOf" => options}
  end

  defp state(shape, limit), do: Map.merge(limit, shape)
end
