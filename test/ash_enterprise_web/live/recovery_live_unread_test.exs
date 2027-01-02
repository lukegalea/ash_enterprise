defmodule AshEnterpriseWeb.RecoveryLiveUnreadTest do
  @moduledoc """
  The recovery surface over a tenant that holds a request this build cannot read: a
  value it does not know, in a column the lists do not show and in one they do. The other
  requests stay on the page, and the one that is missing is said to be. The list of reruns
  stops where the others do, and so does reading it row by row.
  """

  # Not async: `AssistantFixtures.in_zone!/1` rewrites application environment.
  use AshEnterpriseWeb.ConnCase, async: false
  use AshEnterpriseWeb.LiveSettled

  import Ecto.Query, only: [from: 2]

  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{AgentDriftCheck, Explorer}
  alias AshEnterprise.Repo
  alias AshEnterprise.Test.AssistantFixtures, as: F

  # Two requests: the first version's publish, done, and a second's, waiting.
  setup do
    F.in_zone!()
    ctx = F.tenant!()
    F.drifted!(F.published!(ctx))

    assert {:requested, "requested"} =
             AgentDriftCheck.check(AshEnterprise.Assistant.Agent, ctx.tenant)

    rows = Execution.list_invocations!(actor: ctx.actor, tenant: ctx.tenant)
    assert %{succeeded: [done], awaiting_approval: [waiting]} = Enum.group_by(rows, & &1.status)
    Map.merge(ctx, %{done: done, waiting: waiting, conn: sign_in(ctx.user)})
  end

  defp sign_in(user) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    build_conn()
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  # Joined from its parts: whole, it could come to exist as an atom here, and then load.
  defp strange, do: Enum.join(["synthetic", "content"], "_")

  defp set_row!(row, set) do
    {1, _} =
      Repo.update_all(
        from(i in "exec_invocations", where: i.id == type(^row.id, Ecto.UUID)),
        set: set
      )
  end

  test "a request with an unreadable value the lists do not show is listed with the others",
       ctx do
    set_row!(ctx.done, failure_class: strange())
    {:ok, view, _html} = live(ctx.conn, "/app/recovery")

    assert has_element?(view, "#recent-rows-#{ctx.done.id}[data-status=succeeded]")
    assert has_element?(view, "#recent-rows-#{ctx.waiting.id}[data-status=waiting]")
    refute has_element?(view, "#recent-rows-unread")

    assert {items, []} = Explorer.recent(actor: ctx.actor, tenant: ctx.tenant)
    assert "invocation:#{ctx.done.id}" in Enum.map(items, & &1.ref)
  end

  test "a request whose listed columns cannot be read is counted, and the rest are shown",
       ctx do
    set_row!(ctx.done, mode: strange())
    {:ok, view, html} = live(ctx.conn, "/app/recovery")

    assert has_element?(view, "#recent-rows-#{ctx.waiting.id}")
    refute has_element?(view, "#recent-rows-#{ctx.done.id}")
    assert has_element?(view, "#recent-rows-unread", "One invocation could not be read")
    refute has_element?(view, "#uncertain-rows-unread")
    refute html =~ strange()
  end

  test "nothing that can be read is not said to be none", ctx do
    for row <- [ctx.done, ctx.waiting], do: set_row!(row, mode: strange())
    {:ok, view, _html} = live(ctx.conn, "/app/recovery")

    assert has_element?(view, "#recent-rows-unread", "2 invocations could not be read")
    refute has_element?(view, "#recent-rows-none")
    assert has_element?(view, "#uncertain-rows-none")
  end

  test "its own page says it could not be read, not that it is not there", ctx do
    set_row!(ctx.done, failure_class: strange())

    {:ok, view, _html} = live(ctx.conn, "/app/recovery/#{ctx.done.id}")
    assert has_element?(view, "#flash-error", "could not be read")

    {:ok, view, _html} = live(ctx.conn, "/app/recovery/#{Ash.UUID.generate()}")
    assert has_element?(view, "#flash-error", "No invocation you can read has this id")
  end

  test "a request another person may not read is not counted as unread", ctx do
    set_row!(ctx.done, mode: strange())
    stranger = F.colleague!(ctx)
    {:ok, view, _html} = live(sign_in(stranger.user), "/app/recovery")

    refute has_element?(view, "#recent-rows-unread")
  end

  # Reruns of `ctx.done`, each so many minutes after it, copied from the waiting request.
  defp reruns!(ctx, first..last//1) do
    Repo.query!(
      """
      INSERT INTO exec_invocations
      SELECT (jsonb_populate_record(i, jsonb_build_object(
        'id', gen_random_uuid(),
        'invocation_key', i.invocation_key || ':' || n,
        'rerun_of_id', $2::uuid,
        'created_on', i.created_on + n * interval '1 minute'
      ))).*
      FROM exec_invocations i, generate_series($3::int, $4::int) n
      WHERE i.id = $1::uuid
      """,
      [Ecto.UUID.dump!(ctx.waiting.id), Ecto.UUID.dump!(ctx.done.id), first, last]
    )
  end

  defp shown(view),
    do:
      view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#reruns li") |> Enum.count()

  test "the newest reruns are listed, and the page says when there are more", ctx do
    reruns!(ctx, 1..30)
    {:ok, view, _html} = live(ctx.conn, "/app/recovery/#{ctx.done.id}")
    assert shown(view) == 30
    refute has_element?(view, "#reruns-more")

    reruns!(ctx, 31..31)
    {:ok, view, _html} = live(ctx.conn, "/app/recovery/#{ctx.done.id}")
    assert shown(view) == 30
    assert has_element?(view, "#reruns-more", "only the newest 30 are listed")
  end

  test "reading the reruns row by row stops at the same number", ctx do
    reruns!(ctx, 1..32)

    Repo.update_all(
      from(i in "exec_invocations", where: i.rerun_of_id == type(^ctx.done.id, Ecto.UUID)),
      set: [mode: strange()]
    )

    {:ok, view, _html} = live(ctx.conn, "/app/recovery/#{ctx.done.id}")

    assert has_element?(view, "#reruns-unread", "30 invocations could not be read")
    assert has_element?(view, "#reruns-more")
  end

  test "a rerun that cannot be read does not hide the request it reran", ctx do
    set_row!(ctx.waiting, mode: strange(), rerun_of_id: Ecto.UUID.dump!(ctx.done.id))
    {:ok, view, _html} = live(ctx.conn, "/app/recovery/#{ctx.done.id}")

    assert has_element?(view, "#invocation-#{ctx.done.id}")
    assert has_element?(view, "#reruns-unread", "One invocation could not be read")
  end
end
