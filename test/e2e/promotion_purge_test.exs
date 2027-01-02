defmodule AshEnterpriseWeb.E2E.PromotionPurgeTest do
  @moduledoc """
  Purging what a slot served before ends the way back, so its button on `/app/promotions`
  asks first: it opens the dialog, in the slot's own words, and releases nothing until the
  dialog's own button is pressed. At desktop and phone width. SYNTHETIC data only.
  """

  # Serial: the pointer of each slot is in :persistent_term.
  use AshBrowserTests.Case, async: false

  alias AshBrowserTests.Browser
  alias AshBrowserTests.RowActions
  alias AshEnterprise.Test.{DailyFixtures, PromotionSlots}
  alias AshEnterpriseWeb.E2E.Login

  setup do
    admin = DailyFixtures.tenant!(operator?: true)
    Map.put(PromotionSlots.switched!(), :admin, admin)
  end

  @tag browser_context_opts: [viewport: %{width: 1440, height: 900}]
  test("the purge button asks first at desktop width", context, do: asks_first(context))

  @tag browser_context_opts: [viewport: %{width: 390, height: 844}]
  test("the purge button asks first at phone width", context, do: asks_first(context))

  defp asks_first(%{conn: conn, slot: slot} = context) do
    conn =
      conn
      |> Login.as(context.admin)
      |> PhoenixTest.visit("/app/promotions")
      |> Browser.assert_connected()
      |> Browser.assert_deep(~s([data-a2ui-row-id="#{slot.id}"]), text: slot.key, timeout: 15_000)
      |> PhoenixTest.click_button("More actions")
      |> PhoenixTest.Playwright.click(~s(internal:role=menuitem[name="Purge now"i]))
      |> Browser.assert_deep("[role=dialog]", text: "Purge what #{slot.key} served before?")
      |> Browser.assert_deep("[role=dialog]", text: "there is no going back to it")

    assert PromotionSlots.reload(slot).retired_candidate_id == context.retired.id

    conn
    |> RowActions.confirm(%{confirm_label: "Purge"})
    |> Browser.assert_deep("*", text: "Purge now completed.", timeout: 15_000)

    assert PromotionSlots.reload(slot).retired_candidate_id == nil
  end
end
