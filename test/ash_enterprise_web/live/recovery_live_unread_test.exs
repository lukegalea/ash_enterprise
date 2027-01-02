defmodule AshEnterpriseWeb.RecoveryLiveUnreadTest do
  @moduledoc """
  The recovery surface over a tenant that holds a request this build cannot read: an old
  approval basis in a column the lists do not show, and a value in one they do. The other
  requests stay on the page, and the one that is missing is said to be.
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
  defp old_basis, do: Enum.join(["sole", "administrator"], "_")
  defp strange, do: Enum.join(["synthetic", "content"], "_")

  defp set_row!(row, set) do
    {1, _} =
      Repo.update_all(
        from(i in "exec_invocations", where: i.id == type(^row.id, Ecto.UUID)),
        set: set
      )
  end

  test "a request approved on a basis that is gone is listed with the others", ctx do
    set_row!(ctx.done, approval_basis: old_basis())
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
    set_row!(ctx.done, approval_basis: old_basis())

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

  test "a rerun that cannot be read does not hide the request it reran", ctx do
    set_row!(ctx.waiting, mode: strange(), rerun_of_id: Ecto.UUID.dump!(ctx.done.id))
    {:ok, view, _html} = live(ctx.conn, "/app/recovery/#{ctx.done.id}")

    assert has_element?(view, "#invocation-#{ctx.done.id}")
    assert has_element?(view, "#reruns-unread", "One invocation could not be read")
  end
end
