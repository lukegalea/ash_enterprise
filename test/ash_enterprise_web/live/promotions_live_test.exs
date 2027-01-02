defmodule AshEnterpriseWeb.PromotionsLiveTest do
  @moduledoc """
  `/app/promotions` (`AshEnterpriseWeb.A2ui.PromotionsUI`): a slot's acts run from its row
  for the platform operator and for nobody else, and the page says what is kept.
  SYNTHETIC data only.
  """

  # Serial: the pointer of each slot is in :persistent_term.
  use AshEnterpriseWeb.ConnCase, async: false

  import AshEnterprise.Test.DailyFixtures
  import Phoenix.LiveViewTest

  alias AshEnterprise.A2uiMessage
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Promotion.Slot
  alias AshEnterprise.Test.PromotionSlots
  alias AshEnterpriseWeb.A2ui.PromotionsUI

  @path "/app/promotions"

  setup do
    admin = tenant!(builder?: true)
    operator = member!(admin, "Platform staff", [])
    Seeder.grant_platform_operator(operator.user)

    Map.merge(PromotionSlots.switched!(), %{admin: admin, operator: operator})
  end

  test "an administrator's click changes nothing", ctx do
    view = open!(ctx.admin)

    for act <- ~w(rollback purge_now),
        do: assert(inspect(click!(view, act, ctx.slot), limit: :infinity) =~ "FORBIDDEN")

    kept = PromotionSlots.reload(ctx.slot)
    assert {kept.epoch, kept.retired_candidate_id} == {1, ctx.retired.id}
  end

  test "the platform operator rolls back and then purges", ctx do
    view = open!(ctx.operator)

    click!(view, "rollback", ctx.slot)
    assert %{epoch: 2, retired_candidate_id: retired} = PromotionSlots.reload(ctx.slot)
    assert retired == ctx.current.id

    click!(view, "purge_now", ctx.slot)
    assert PromotionSlots.reload(ctx.slot).retired_candidate_id == nil
  end

  test "the page says the retired one is kept until the platform operator purges it", ctx do
    {:ok, view, _html} = live(sign_in(ctx.admin), @path)
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
    assert inspect(messages, limit: :infinity) =~ "stays as Retired until they purge it"
  end

  test "the page says that the next promotion waits for a purge", ctx do
    {:ok, view, _html} = live(sign_in(ctx.operator), @path)
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
    assert inspect(messages, limit: :infinity) =~ "The next promotion waits for that purge."
  end

  test "a refusal is read in words", ctx do
    view = open!(ctx.operator)

    promote = inspect(click!(view, "promote", ctx.slot), limit: :infinity)
    assert promote =~ "Purge that first, then promote."
    refute promote =~ "old_unreleased"

    AshPromotion.Counters.enter(ctx.retired.id)
    on_exit(fn -> AshPromotion.Counters.leave(ctx.retired.id) end)
    purge = inspect(click!(view, "purge_now", ctx.slot), limit: :infinity)
    assert purge =~ "still in use. Try again in a few minutes."
    assert PromotionSlots.reload(ctx.slot).retired_candidate_id == ctx.retired.id
  end

  test "purging asks first, and says what it ends", ctx do
    {:ok, view, _html} = live(sign_in(ctx.operator), @path)
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)
    page = inspect(messages, limit: :infinity)
    assert page =~ "Purge what #{ctx.slot.key} served before?"
    assert page =~ "there is no going back"

    assert %{confirm: :destructive} =
             Enum.find(AshA2ui.Info.action_settings(PromotionsUI), &(&1.name == :purge_now))

    assert AshAgent.Effects.Info.effect(Slot, :purge_now).destructive?
  end

  defp open!(person) do
    {:ok, view, _html} = live(sign_in(person), @path)
    assert_push_event(view, "a2ui:messages", %{messages: _bootstrap}, 5_000)
    view
  end

  defp click!(view, act, slot) do
    context = %{"action" => act, "recordId" => slot.id, "component" => "slots"}
    render_hook(view, "a2ui:message", A2uiMessage.ash_action("promotions", "invoke", context))
    answer(view)
  end

  # The page runs the act on its own time; the answer to the click ends with its response.
  defp answer(view) do
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 10_000)

    if Enum.any?(messages, &Map.has_key?(&1, "agentFunctionResponse")),
      do: messages,
      else: messages ++ answer(view)
  end

  defp sign_in(person) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(person.user)

    build_conn()
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end
end
