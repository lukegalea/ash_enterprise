defmodule AshEnterprise.Promotion.ResidualTest do
  @moduledoc """
  The residual route (invariant I9 — an unknown is never coerced): a `:question`
  target naming a judged question asks its generated judge action, and a target
  that names nothing real is an unknown, never a guess. The kinds this host cannot
  answer today — `:human_verdict` (a verdict request here is a banding built from
  judgments, and an ask has none yet) and `:attention` (the entry needs the real
  slot's subject, PR C's `agent.gate`) — answer `{:unknown, ref}` with the ref
  naming which route an unknown took, so the slot's reading and the seam journal
  show it. SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: true

  alias AshEnterprise.Promotion.Residual
  alias AshPromotion.Packet

  @request_id "00000000-0000-0000-0000-000000000001"

  defp packet do
    %Packet{
      request_id: @request_id,
      slot_key: "residual.slot",
      epoch: 0,
      candidate_id: Ash.UUID.generate(),
      artifact_digest: "SYNTHETIC: residual candidate digest",
      needs: [],
      payload: %{"amount_cents" => 500}
    }
  end

  test "a question naming a real judged question asks its judge action" do
    route = %{
      "kind" => "question",
      "target" => "AshEnterprise.Mdm.MatchCandidate#records_describe_same_entity"
    }

    # The judge action is found and run as machinery; with no instrument in the
    # test it fails, and the route refuses — it never guesses.
    assert {:error, {:judge_failed, "records_describe_same_entity", _error}} =
             Residual.route(route, packet(), %{})
  end

  test "a question naming a resource with no such judged question is an unknown" do
    route = %{"kind" => :question, "target" => "AshEnterprise.SystemOne.Fact#never_declared"}

    assert {:unknown, ref} = Residual.route(route, packet(), %{})
    assert ref["kind"] == :question
    assert ref["target"] == "AshEnterprise.SystemOne.Fact#never_declared"
    assert ref["request_id"] == @request_id
  end

  test "a question naming no resource at all is an unknown" do
    route = %{"kind" => "question", "target" => "AshEnterprise.Nowhere#anything"}

    assert {:unknown, _ref} = Residual.route(route, packet(), %{})
  end

  test "human_verdict, attention and none are unknowns, honestly" do
    for kind <- ["human_verdict", :human_verdict, "attention", :attention, "none"] do
      route = %{"kind" => kind, "target" => "somewhere"}

      assert {:unknown, ref} = Residual.route(route, packet(), %{})
      assert ref["kind"] == kind
      assert ref["request_id"] == @request_id
    end
  end

  test "a route with no kind is an unknown" do
    assert {:unknown, ref} = Residual.route(%{}, packet(), %{})
    assert ref["kind"] == "none"
    assert ref["target"] == nil
  end
end
