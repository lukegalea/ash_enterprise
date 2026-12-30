defmodule AshEnterpriseWeb.ApiContractDiffTest do
  @moduledoc """
  What the API contract check lets through without an announcement, and what it must not
  (`AshEnterpriseWeb.ApiContract.Diff`). The documents are small ones written here, so the
  tests do not move with the pinned contract.
  """

  use ExUnit.Case, async: true

  alias AshEnterpriseWeb.ApiContract.{Diff, EnforcedLimits}

  @sdl "type Query {\n  id: ID\n}\n"
  @body "property:post /api/json/teams.requestBody.content.application/vnd.api+json.schema.data.attributes."
  @null %{"type" => "null"}

  # One route that takes `request` in its body, answers with `response`, and is filtered by
  # the component `team-filter`. Each is a map of property name to schema.
  defp doc(parts) do
    %{
      "paths" => %{
        "/api/json/teams" => %{
          "post" => %{
            "parameters" => [
              %{
                "name" => "filter",
                "in" => "query",
                "required" => false,
                "schema" => %{"$ref" => "#/components/schemas/team-filter"}
              },
              %{
                "name" => "sort",
                "in" => "query",
                "required" => false,
                "schema" => parts[:param] || %{"type" => "string"}
              }
            ],
            "requestBody" => %{
              "content" => %{
                "application/vnd.api+json" => %{
                  "schema" =>
                    object(%{"data" => object(%{"attributes" => object(parts[:request])})})
                }
              }
            },
            "responses" => %{
              "200" => %{
                "content" => %{
                  "application/vnd.api+json" => %{
                    "schema" => %{"$ref" => "#/components/schemas/team"}
                  }
                }
              }
            }
          }
        }
      },
      "components" => %{
        "schemas" => %{
          "team" => object(parts[:response]),
          "team-filter" => object(parts[:filter])
        }
      }
    }
  end

  defp object(properties, extra \\ %{}),
    do: Map.merge(%{"type" => "object", "properties" => properties || %{}}, extra)

  defp breaking(old, new), do: Diff.classify({doc(old), @sdl}, {doc(new), @sdl}).breaking

  defp field(part, name, old, new),
    do: breaking([{part, %{name => old}}], [{part, %{name => new}}])

  defp nullable(schema), do: %{"anyOf" => [schema, @null]}

  describe "annotation text" do
    test "changing it on a property, a parameter or inside a schema is not breaking" do
      string = %{"type" => "string"}

      for {old, new} <- [
            {string, Map.put(string, "description", "new")},
            {Map.put(string, "example", "a"), Map.put(string, "title", "T")},
            {nullable(string), nullable(Map.put(string, "description", "new"))},
            {%{"type" => "array", "items" => string},
             %{"type" => "array", "items" => Map.put(string, "description", "new")}},
            {%{"type" => "array", "items" => object(%{"a" => string})},
             %{"type" => "array", "items" => object(%{"a" => Map.put(string, "example", "x")})}}
          ] do
        assert field(:request, "name", old, new) == []
        assert field(:response, "name", old, new) == []
        assert breaking([param: old], param: new) == []
      end
    end

    test "a property named after an annotation is shape: removing it is breaking" do
      for name <- ~w(description title example), part <- [:request, :response] do
        assert [%{reason: "removed", element: element}] =
                 breaking([{part, %{name => %{"type" => "string"}}}], [{part, %{}}])

        assert String.ends_with?(element, "." <> name)
      end
    end

    test "such a property removed from a nested object is breaking too" do
      list = fn properties -> %{"type" => "array", "items" => object(properties)} end
      text = %{"type" => "string"}

      findings =
        field(
          :response,
          "lines",
          list.(%{"id" => text, "description" => text}),
          list.(%{"id" => text})
        )

      assert "property:components.team.lines.items.description" in Enum.map(
               findings,
               & &1.element
             )
    end

    test "text inside data is data: an enum or default that reads like an annotation is compared" do
      default = fn text -> %{"type" => "object", "default" => %{"description" => text}} end
      assert [%{reason: "type changed"}] = field(:request, "x", default.("a"), default.("b"))
    end
  end

  describe "shape" do
    test "a changed type, format or pattern is breaking, in either direction" do
      for part <- [:request, :response],
          {old, new} <- [
            {%{"type" => "string"}, %{"type" => "integer"}},
            {%{"type" => "string", "format" => "uuid"}, %{"type" => "string"}},
            {nullable(%{"type" => "string"}), nullable(%{"type" => "integer"})},
            {%{"type" => "string", "pattern" => "^b"}, %{"type" => "string", "pattern" => "^a"}}
          ] do
        assert [%{reason: "type changed"}] = field(part, "name", old, new)
      end
    end

    test "a change of type is not hidden by a change of text beside it" do
      assert [%{reason: "type changed"}] =
               field(:request, "name", %{"type" => "string", "description" => "a"}, %{
                 "type" => "integer",
                 "description" => "b"
               })
    end

    test "a narrowed or renamed enum is breaking; one that only gained a value is not" do
      enum = &%{"type" => "string", "enum" => &1}

      for part <- [:request, :response] do
        assert [%{reason: "type changed"}] = field(part, "kind", enum.(~w(a b)), enum.(~w(a)))
        assert [%{reason: "type changed"}] = field(part, "kind", enum.(~w(a b)), enum.(~w(a c)))

        assert [%{reason: "type changed"}] =
                 field(part, "kind", %{"type" => "string"}, enum.(~w(a)))

        assert field(part, "kind", enum.(~w(a)), enum.(~w(a b))) == []
      end

      assert [%{reason: "type changed"}] = breaking([param: enum.(~w(a b))], param: enum.(~w(a)))
    end

    test "a required field added to a request is breaking" do
      old = doc(request: %{})

      new =
        put_in(
          doc(request: %{"code" => %{"type" => "string"}}),
          ~w(paths /api/json/teams post requestBody content application/vnd.api+json schema
             properties data properties attributes required),
          ["code"]
        )

      assert [%{reason: "added as required", element: @body <> "code"}] =
               Diff.classify({old, @sdl}, {new, @sdl}).breaking
    end
  end

  describe "null" do
    test "dropped from a response property is not breaking, however the document writes it" do
      string = %{"type" => "string"}
      assert field(:response, "note", nullable(string), string) == []
      assert field(:response, "note", Map.put(string, "nullable", true), string) == []

      three = [string, %{"type" => "integer"}]

      assert field(:response, "note", %{"anyOf" => three ++ [@null]}, %{"anyOf" => three}) == []
    end

    test "dropped from a request property or a filter is breaking" do
      string = %{"type" => "string"}

      for part <- [:request, :filter] do
        assert [%{reason: "type changed"}] = field(part, "note", nullable(string), string)

        assert [%{reason: "type changed"}] =
                 field(part, "note", Map.put(string, "nullable", true), string)
      end
    end

    test "dropped from a component that a request also carries is breaking" do
      shared = fn note ->
        put_in(
          doc(response: %{"note" => note}),
          ~w(paths /api/json/teams post requestBody content application/vnd.api+json schema),
          %{"$ref" => "#/components/schemas/team"}
        )
      end

      string = %{"type" => "string"}

      assert [%{reason: "type changed"}] =
               Diff.classify({shared.(nullable(string)), @sdl}, {shared.(string), @sdl}).breaking
    end

    test "added to a response, or dropped along with another change, is breaking" do
      string = %{"type" => "string"}
      assert [_] = field(:response, "note", string, nullable(string))
      assert [_] = field(:response, "note", nullable(string), %{"type" => "integer"})

      # A limit stated at the same time is the one other change allowed with it.
      assert field(:response, "note", nullable(string), Map.put(string, "maxLength", 5)) == []
    end
  end

  describe "a limit newly documented" do
    @string %{"type" => "string"}

    test "is not breaking on a request property the reviewed list names, at that limit" do
      limited = Map.put(@string, "maxLength", 2000)
      assert EnforcedLimits.all()[@body <> "description"] == %{"maxLength" => 2000}

      assert field(:request, "description", @string, limited) == []
      assert field(:request, "description", nullable(@string), nullable(limited)) == []
    end

    test "is breaking on any other request property" do
      limited = Map.put(@string, "maxLength", 2000)

      assert [%{reason: "type changed"}] = field(:request, "nickname", @string, limited)
      assert [%{reason: "type changed"}] = field(:filter, "description", @string, limited)
      assert [%{reason: "type changed"}] = breaking([param: @string], param: limited)
    end

    test "is breaking at another limit, of another kind, replacing one, or with another change" do
      for new <- [
            Map.put(@string, "maxLength", 1999),
            Map.put(@string, "minLength", 1),
            Map.merge(@string, %{"maxLength" => 2000, "pattern" => "^a"}),
            %{"type" => "integer", "maxLength" => 2000}
          ] do
        assert [%{reason: "type changed"}] = field(:request, "description", @string, new)
      end

      assert [_] =
               field(
                 :request,
                 "description",
                 Map.put(@string, "maxLength", 3000),
                 Map.put(@string, "maxLength", 2000)
               )

      # `null` refused as well as the limit stated
      assert [_] =
               field(
                 :request,
                 "description",
                 nullable(@string),
                 Map.put(@string, "maxLength", 2000)
               )
    end

    test "on a response property is not breaking; moving or removing one is" do
      limit = &Map.put(@string, "maxLength", &1)
      assert field(:response, "description", @string, limit.(2000)) == []
      assert field(:response, "description", nullable(@string), nullable(limit.(9))) == []
      list = &%{"type" => "array", "items" => &1}
      assert field(:response, "names", nullable(list.(@string)), list.(limit.(160))) == []

      assert [_] = field(:response, "description", limit.(9), limit.(10))
      assert [_] = field(:response, "description", limit.(9), @string)

      assert [_] =
               field(
                 :response,
                 "names",
                 list.(@string),
                 list.(%{"type" => "integer", "maxLength" => 9})
               )
    end
  end
end
