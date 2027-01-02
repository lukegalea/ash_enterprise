defmodule AshEnterpriseWeb.Bpmn.CatalogLiveTest do
  @moduledoc """
  The process and decision catalogues show the version a start would run, whatever else is
  published, and lead to the page where another is put in use, as the editors do.
  """

  # Async in the :platform_tenant group: these files write fixed rows (baselines, catalogues,
  # agents registered from code) into the one platform organization, so they run one after
  # another, and alongside every other async file.
  use AshEnterpriseWeb.ConnCase, async: true, group: :platform_tenant

  import Phoenix.LiveViewTest

  alias AshEnterprise.Bpmn.Definition, as: ProcessDefinition
  alias AshEnterprise.Decisions.Definition, as: DecisionDefinition
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.Process.{Binding, Resolver, Version}
  alias AshEnterprise.Test.DailyFixtures

  @xml %{
    process: File.read!("priv/bpmn/morning_brief.bpmn"),
    decision: File.read!("priv/dmn/access_request_risk.dmn")
  }

  setup %{conn: conn} do
    platform = Seeder.seed_platform_organization()
    on_exit(&Resolver.forget_platform_tenant/0)
    admin = DailyFixtures.tenant!()
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(admin.user)

    conn =
      conn |> Plug.Test.init_test_session(%{}) |> Plug.Conn.put_session("user_token", token)

    %{conn: conn, admin: admin, tenant: admin.tenant, platform: platform.id}
  end

  defp publish!(kind, key, tenant) do
    resource = if kind == :process, do: ProcessDefinition, else: DecisionDefinition
    opts = [actor: SystemActor.process(), tenant: tenant]
    %{key: key, name: key, xml: @xml[kind]} |> resource.create!(opts) |> resource.publish!(opts)
  end

  defp use!(kind, definition, ctx) do
    opts = [actor: SystemActor.process(), tenant: ctx.tenant]
    binding = Binding.by_key!(kind, definition.key, opts ++ [not_found_error?: false])
    seen = Version.mark(binding, Resolver.runs(kind, definition.key, ctx.tenant))
    Binding.use_version!(kind, definition.id, seen, actor: ctx.admin.actor, tenant: ctx.tenant)
  end

  # The text of the key's row, from a fresh visit.
  defp shown(ctx, path, key) do
    {:ok, view, _html} = live(ctx.conn, path)

    view
    |> element(~s([id="catalog-#{key}"]))
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
  end

  for {kind, path} <- [process: "/app/processes", decision: "/app/decisions"] do
    test "a #{kind}: an older platform version somebody chose is what the row says", ctx do
      key = "catalogue.#{unquote(kind)}"
      v1 = publish!(unquote(kind), key, ctx.platform)
      publish!(unquote(kind), key, ctx.platform)
      assert shown(ctx, unquote(path), key) =~ ~r/v2\s+published/

      use!(unquote(kind), v1, ctx)
      row = shown(ctx, unquote(path), key)
      assert row =~ ~r/v1\s+published/
      assert row =~ "platform baseline"
      assert row =~ "s v2 was published since and is not in use"
    end

    test "a #{kind}: the organization's own copy is shown once it is in use, not once it is published",
         ctx do
      key = "catalogue.own.#{unquote(kind)}"
      publish!(unquote(kind), key, ctx.platform)
      publish!(unquote(kind), key, ctx.platform)
      own = publish!(unquote(kind), key, ctx.tenant)

      row = shown(ctx, unquote(path), key)
      assert row =~ ~r/v2\s+published/
      assert row =~ "platform baseline"
      assert row =~ "your v1 was published since and is not in use"
      use!(unquote(kind), own, ctx)
      row = shown(ctx, unquote(path), key)
      assert row =~ ~r/v1\s+published\s+customized/
      refute row =~ "not in use"
    end
  end

  test "with no baseline an own process runs as soon as it is published, and a decision does not",
       ctx do
    publish!(:process, "catalogue.only", ctx.tenant)
    publish!(:decision, "catalogue.only", ctx.tenant)

    assert shown(ctx, "/app/processes", "catalogue.only") =~ ~r/v1\s+published\s+customized/
    assert shown(ctx, "/app/decisions", "catalogue.only") =~ "nothing in use"
  end

  test "the rows and the editors lead to that one's versions", ctx do
    publish!(:process, "morning.brief", ctx.platform)
    publish!(:decision, "access_request.risk", ctx.platform)

    for {list, editor, kind, key} <- [
          {"/app/processes", "/app/processes/morning.brief/designer", "process", "morning.brief"},
          {"/app/decisions", "/app/decisions/access_request.risk/editor", "decision",
           "access_request.risk"}
        ] do
      {:ok, view, _html} = live(ctx.conn, list)

      {:error, {:live_redirect, %{to: to}}} =
        view |> element(~s([id="versions-#{key}"])) |> render_click()

      assert %{"q" => %{"search" => ^key, "filters" => %{"kind" => ^kind}}} =
               to |> URI.parse() |> Map.fetch!(:query) |> Plug.Conn.Query.decode()

      {:ok, view, _html} = live(ctx.conn, editor)
      assert has_element?(view, "#versions-link")

      assert {:error, {:live_redirect, %{to: ^to}}} =
               view |> element("#versions-link") |> render_click()

      # The page opens on that key alone.
      {:ok, view, _html} = live(ctx.conn, to)
      assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
      assert [%{"key" => ^key}] = records(messages)
    end
  end

  defp records(messages) do
    Enum.find_value(messages, fn
      %{"createSurface" => %{"dataModel" => %{"records" => records}}} -> records
      %{"updateDataModel" => %{"value" => %{"records" => records}}} -> records
      _other -> nil
    end)
  end
end
