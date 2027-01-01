defmodule AshEnterprise.Promotion.PostureTest do
  @moduledoc """
  The promotion resources' posture (ADR 0059, ADR 0102): `promote`, `rollback` and
  `purge_now` are a person's acts — the `oban` system actor is refused and a person's
  own grants admit them; `build_shadow`, `purge`, `record_reading`,
  `demote_by_guard`, the candidate's transitions and the seam journal's writes are
  machinery's — the `oban` system actor reaches them and no person does. The
  scheduled sweeps are named neither: they run with no actor at all, through
  `AshEnterprise.Security.Checks.ScheduledTrigger` (`SlotSweepsTest`).
  SYNTHETIC data only.
  """
  use AshEnterprise.DataCase, async: true
  import AshEnterprise.Test.DailyFixtures
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Promotion.{Candidate, SeamRow, Slot}
  alias AshEnterprise.SystemOne.FilterProposal
  alias AshPromotion.Error, as: Refusal

  setup do
    ctx = tenant!()
    grants = for right <- [:read, :create, :write], do: {Slot, right, :global}
    person = member!(ctx, "Promoter", grants)

    slot =
      Ash.create!(Slot, %{key: "posture.slot", contract: %{"input" => %{}, "output" => "string"}},
        action: :open,
        authorize?: false
      )

    proposal =
      Ash.create!(
        FilterProposal,
        %{
          source: "SYNTHETIC",
          profile: "SYNTHETIC",
          question_id: Ecto.UUID.generate(),
          nl_text: "SYNTHETIC policy text",
          nl_digest: "SYNTHETIC: nl digest",
          wire_question_hash: "SYNTHETIC: wire hash",
          queryables_hash: "SYNTHETIC: queryables hash",
          document: %{"SYNTHETIC" => true}
        },
        action: :propose,
        authorize?: false,
        tenant: ctx.tenant
      )

    candidate = draft_candidate(slot, proposal.id, ctx.tenant)
    %{ctx: ctx, person: person, oban: SystemActor.oban(), slot: slot, candidate: candidate}
  end

  describe "the person's acts" do
    test "promote is refused to the machinery actor, reached by a person's grants", %{
      slot: slot,
      oban: oban,
      person: person,
      ctx: ctx
    } do
      # The posture is authorization, and a refused act never runs: this fixture
      # state fails the act's own validations first (an `Ash.update` returns the
      # Invalid before the authorizer is asked), which would make a Forbidden
      # assert pass for the wrong reason. `Ash.can?` asks the gate itself.
      refute Ash.can?({slot, :promote}, oban)
      assert Ash.can?({slot, :promote}, person.actor, tenant: ctx.tenant)
    end

    test "rollback is refused to the machinery actor, reached by a person's grants", %{
      slot: slot,
      oban: oban,
      person: person,
      ctx: ctx
    } do
      refute Ash.can?({slot, :rollback}, oban)
      assert Ash.can?({slot, :rollback}, person.actor, tenant: ctx.tenant)

      # A person whose grants admit the act gets past the posture gate; the act's
      # own validations then refuse it (no retired candidate to roll back), which
      # is the act refusing, not the posture.
      assert {:error, error} =
               Ash.update(slot, %{}, action: :rollback, actor: person.actor, tenant: ctx.tenant)

      assert {:error, {:unexpected_status, :slot, :no_retired}} = Refusal.from({:error, error})
    end

    test "purge_now is refused to the machinery actor, and answers a person with the sweep",
         %{slot: slot, oban: oban, person: person, ctx: ctx} do
      refute Ash.can?({slot, :purge_now}, oban)
      assert Ash.can?({slot, :purge_now}, person.actor, tenant: ctx.tenant)

      # The person's go-at the machinery purge: the sweep act runs as the `oban`
      # system actor and every refusal is its telemetry, so with nothing retired
      # the act answers the slot as it was and changes nothing.
      assert {:ok, after_sweep} =
               Ash.update(slot, %{}, action: :purge_now, actor: person.actor, tenant: ctx.tenant)

      assert after_sweep.retired_candidate_id == nil
      assert after_sweep.epoch == 0
    end
  end

  describe "the machinery's acts" do
    test "build_shadow is the machinery actor's, and no person's", %{
      slot: slot,
      candidate: candidate,
      oban: oban,
      person: person,
      ctx: ctx
    } do
      refute Ash.can?({slot, :build_shadow}, person.actor, tenant: ctx.tenant)
      assert Ash.can?({slot, :build_shadow}, oban)

      # The machinery actor gets past the gate; the act's own validations then
      # refuse it — the linked proposal's check is :unchecked — which is the act
      # refusing, not the posture.
      assert {:error, error} =
               Ash.update(slot, %{candidate_id: candidate.id}, action: :build_shadow, actor: oban)

      assert {:error, {:check_not_passed, :unchecked}} = Refusal.from({:error, error})
    end

    test "purge and demote_by_guard are the machinery actor's, refused to a person", %{
      slot: slot,
      oban: oban,
      person: person,
      ctx: ctx
    } do
      for action <- [:purge, :demote_by_guard] do
        refute Ash.can?({slot, action}, person.actor, tenant: ctx.tenant)
        assert Ash.can?({slot, action}, oban)

        assert {:error, error} = Ash.update(slot, %{}, action: action, actor: oban)

        assert {:error, {:unexpected_status, :slot, :no_retired}} =
                 Refusal.from({:error, error})
      end
    end

    test "record_reading is the machinery actor's, and stores the reading", %{
      slot: slot,
      oban: oban,
      person: person,
      ctx: ctx
    } do
      refute Ash.can?({slot, :record_reading}, person.actor, tenant: ctx.tenant)
      assert Ash.can?({slot, :record_reading}, oban)

      assert {:ok, read} =
               Ash.update(slot, %{reading: %{"asks" => 1, "unknown_share" => 0.0}},
                 action: :record_reading,
                 actor: oban
               )

      assert read.reading == %{"asks" => 1, "unknown_share" => 0.0}
    end

    test "a candidate's verify is machinery's, and a person is refused", %{
      candidate: candidate,
      person: person,
      oban: oban
    } do
      refute Ash.can?({candidate, :verify}, person.actor)
      assert Ash.can?({candidate, :verify}, oban)

      # The package's own machinery path (authorization off, the way its changes
      # run) reaches it: the fixture decoder prepares, so the candidate is
      # verified — `prepared_hash` is what the decoder actually loaded.
      assert {:ok, verified} = Ash.update(candidate, %{}, action: :verify, authorize?: false)
      assert verified.prepared_hash == "SYNTHETIC: candidate digest"
    end

    test "the seam journal's writes are machinery's", %{
      slot: slot,
      candidate: candidate,
      oban: oban,
      person: person
    } do
      refute Ash.can?({SeamRow, :record}, person.actor)
      assert Ash.can?({SeamRow, :record}, oban)
      assert {:ok, _row} = Ash.create(SeamRow, seam_row(slot, candidate, 1), actor: oban)
    end
  end

  defp draft_candidate(slot, proposal_id, tenant) do
    Ash.create!(
      Candidate,
      %{
        slot_id: slot.id,
        kind: :rule,
        artifact: %{
          "type" => "rule_set",
          "key" => slot.key,
          "version" => 1,
          "content_hash" => "SYNTHETIC: candidate digest",
          "locator" => %{}
        },
        claim: :equivalent,
        decoder: AshEnterprise.Test.PromotionDecoder,
        proposal: %{
          "resource" => "AshEnterprise.SystemOne.FilterProposal",
          "id" => proposal_id,
          "tenant" => tenant
        }
      },
      action: :propose,
      authorize?: false
    )
  end

  defp seam_row(slot, candidate, seq),
    do: %{
      slot_id: slot.id,
      candidate_id: candidate.id,
      epoch: 0,
      seq: seq,
      request_id: Ash.UUID.generate(),
      request: %{"amount_cents" => 100 * seq},
      result: %{"status" => "answered", "value" => "routine"}
    }
end
