defmodule AshEnterpriseWeb.ApiContractEnforcedLimitsTest do
  @moduledoc """
  The proof behind `AshEnterpriseWeb.ApiContract.EnforcedLimits`: the server refuses what
  each entry says it refuses, over the wire. An entry with no case here fails.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterpriseWeb.ApiContract.EnforcedLimits

  test "every reviewed limit is enforced: a value at it is accepted, one past it is refused" do
    admin = DailyFixtures.tenant!()
    refute EnforcedLimits.all() == %{}

    for {element, limits} <- EnforcedLimits.all() do
      assert [{"maxLength", max}] = Map.to_list(limits)

      assert [_, path, field] =
               Regex.run(~r{^property:post (\S+)\.requestBody\..*\.attributes\.(\w+)$}, element)

      # Two bytes and one character each: the document counts characters.
      at_limit = String.duplicate("é", max)

      assert %{status: 201} = post_with(admin.user, path, field, at_limit)

      refused = post_with(admin.user, path, field, at_limit <> "é")
      assert refused.status == 400, "#{element} accepted #{max + 1} characters"

      assert [%{"source" => %{"pointer" => pointer}}] = json_response(refused, 400)["errors"]
      assert pointer == "/data/attributes/#{field}"
    end
  end

  defp post_with(user, path, field, value) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    {type, required} =
      case path do
        "/api/json/teams" ->
          {"team", %{}}

        "/api/json/business_units" ->
          {"business_unit", %{"parent_business_unit_id" => user.owning_business_unit_id}}
      end

    attributes =
      %{"name" => "Limit #{System.unique_integer([:positive])}"}
      |> Map.merge(required)
      |> Map.put(field, value)

    build_conn()
    |> put_req_header("accept", "application/vnd.api+json")
    |> put_req_header("content-type", "application/vnd.api+json")
    |> put_req_header("authorization", "Bearer " <> token)
    |> post(path, Jason.encode!(%{data: %{type: type, attributes: attributes}}))
  end
end
