defmodule AshEnterpriseWeb.E2E.VersionsTest do
  @moduledoc """
  "Use this version" in a real browser, for a process and for a decision: from the catalogue
  row to the page, what the question says, that cancelling changes nothing, and that confirming
  changes what the catalogue and the page then show.
  """

  use AshBrowserTests.Case, async: true

  alias AshBrowserTests.{Browser, RowActions}
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.Process.Resolver
  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterpriseWeb.E2E.Login

  @action %{
    ash_action: :use_version,
    name: "use_version",
    label: "Use this version",
    confirm_label: "Use this version",
    prompt_fields: []
  }

  @cases [
    process:
      {AshEnterprise.Bpmn.Definition, "priv/bpmn/morning_brief.bpmn", "/app/processes",
       "a sub-process they have not reached starts on the chosen version"},
    decision:
      {AshEnterprise.Decisions.Definition, "priv/dmn/access_request_risk.dmn", "/app/decisions",
       "Running cases also use it at steps they have not reached"}
  ]

  for {kind, {resource, file, path, words}} <- @cases do
    test "a #{kind} switches when a person confirms it, and not before", %{conn: conn} do
      admin = DailyFixtures.tenant!()
      platform = Seeder.seed_platform_organization()
      key = "access_request.#{unquote(kind)}_#{System.unique_integer([:positive])}"

      publish = fn tenant ->
        opts = [actor: SystemActor.process(), tenant: tenant]

        %{key: key, name: key, xml: File.read!(unquote(file))}
        |> unquote(resource).create!(opts)
        |> unquote(resource).publish!(opts)
      end

      v1 = publish.(platform.id)
      v2 = publish.(platform.id)
      runs = fn -> Resolver.runs(unquote(kind), key, admin.tenant).id end

      conn =
        conn
        |> Login.as(admin)
        |> PhoenixTest.visit(unquote(path))
        |> Browser.assert_connected()
        |> Browser.assert_deep(~s([id="catalog-#{key}"]), text: "v2")
        |> Browser.deep_click(~s([id="versions-#{key}"]))
        # Another live session, so the browser loads the page anew.
        |> PhoenixTest.assert_path("/app/versions", timeout: 15_000)
        |> Browser.assert_connected()
        |> Browser.assert_deep("[data-a2ui-row-id]", text: "Not in use", timeout: 15_000)
        |> shot("#{unquote(kind)}-list")
        |> ask(v1)
        |> Browser.assert_deep("[role=dialog]", text: "Use the platform's version 1 for #{key}?")
        |> Browser.assert_deep("[role=dialog]", text: unquote(words))
        |> shot("#{unquote(kind)}-question")
        |> Browser.deep_click("[role=dialog] button", text: "Cancel")

      assert runs.() == v2.id

      conn
      |> ask(v1)
      |> RowActions.confirm(@action)
      |> Browser.assert_deep("*",
        text: "New cases of #{key} use the platform's version 1.",
        timeout: 15_000
      )
      |> Browser.assert_deep(~s([data-a2ui-row-id*="#{v1.id}"]), text: "In use")
      |> shot("#{unquote(kind)}-done")
      |> PhoenixTest.visit(unquote(path))
      |> Browser.assert_connected()
      |> Browser.assert_deep(~s([id="catalog-#{key}"]),
        text: "v2 was published since and is not in use"
      )
      |> shot("#{unquote(kind)}-catalogue")
      |> Browser.assert_no_browser_failures()

      assert runs.() == v1.id
    end
  end

  defp ask(conn, %{id: id}),
    do: Browser.deep_click(conn, ~s([data-a2ui-row-id*="#{id}"] button), text: "Use this version")

  defp shot(conn, name), do: PhoenixTest.Playwright.screenshot(conn, "versions-#{name}.png")
end
