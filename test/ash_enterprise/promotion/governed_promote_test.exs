defmodule AshEnterprise.Promotion.GovernedPromoteTest do
  @moduledoc """
  One governed promote, end to end (ADR 0102, I2, I10): the chain runs to a
  complete shadow run with a passing gate, `promote` is the machinery actor's
  refusal and waits for a person, the `promote <slot> <sequence>` verb routes as a
  governed invocation under the person's key, nothing moves while it waits, and
  the person's confirmation runs the act as them — the platform operator —
  `promoted_by_id` is them, and the epoch moved. SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: true

  import AshEnterprise.Test.DailyFixtures

  alias AshAgent.Invocation.Target
  alias AshEnterprise.Acp.Commands
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Actions.ConfirmInvocation
  alias AshEnterprise.Execution.Invocation
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.Promotion.{Candidate, SeamRow, ShadowRun, Slot}
  alias AshEnterprise.SystemOne.FilterProposal
  alias AshPromotion.Error, as: Refusal
  alias AshPromotion.ShadowRunner

  setup do
    ctx = tenant!()
    member = member!(ctx, "Platform staff", [])
    Seeder.grant_platform_operator(member.user)
    person = %{member | actor: actor(member.user)}

    slot =
      Ash.create!(
        Slot,
        %{
          key: "governed.slot",
          title: "A governed slot",
          contract: %{"input" => %{"amount_cents" => "integer"}, "output" => "string"}
        },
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

    candidate =
      Ash.create!(
        Candidate,
        %{
          slot_id: slot.id,
          kind: :rule,
          artifact: %{
            "type" => "rule_set",
            "key" => slot.key,
            "version" => 1,
            "content_hash" => "SYNTHETIC: governed candidate digest",
            "locator" => %{}
          },
          claim: :equivalent,
          decoder: AshEnterprise.Test.PromotionDecoder,
          proposal: %{
            "resource" => "AshEnterprise.SystemOne.FilterProposal",
            "id" => proposal.id,
            "tenant" => ctx.tenant
          }
        },
        action: :propose,
        authorize?: false,
        tenant: ctx.tenant
      )

    # The seam journal's recorded history (machinery): two asks, both answered.
    rows =
      for seq <- 1..2 do
        Ash.create!(
          SeamRow,
          %{
            slot_id: slot.id,
            candidate_id: candidate.id,
            epoch: 0,
            seq: seq,
            request_id: Ash.UUID.generate(),
            request: %{"amount_cents" => 100 * seq},
            result: %{"status" => "answered", "value" => "routine"}
          },
          action: :record,
          actor: SystemActor.oban()
        )
      end

    %{ctx: ctx, person: person, slot: slot, candidate: candidate, proposal: proposal, rows: rows}
  end

  test "a governed promote runs only once the person confirms it", %{
    ctx: ctx,
    person: person,
    slot: slot,
    candidate: candidate,
    proposal: proposal,
    rows: rows
  } do
    oban = SystemActor.oban()

    # I1: the proposal's check is :unchecked — a proposed, unconfirmed proposal —
    # so the shadow refuses.
    assert {:error, error} =
             Ash.update(slot, %{candidate_id: candidate.id}, action: :build_shadow, actor: oban)

    assert {:error, {:check_not_passed, :unchecked}} = Refusal.from({:error, error})

    # The person's confirm on the proposal is the check (the status-only records'
    # whole axis): the same act the queue page records.
    assert {:ok, %{status: :approved}} =
             Ash.update(proposal, %{}, action: :approve, actor: ctx.actor, tenant: ctx.tenant)

    # Machinery shadows the candidate; the run opens keyed to the candidate hash
    # under this slot's contract digest.
    assert {:ok, slot} =
             Ash.update(slot, %{candidate_id: candidate.id}, action: :build_shadow, actor: oban)

    assert slot.shadow_candidate_id == candidate.id
    run = Ash.get!(ShadowRun, slot.shadow_run_id, authorize?: false)
    assert run.candidate_hash == candidate.artifact["content_hash"]
    assert run.contract_digest == slot.contract_digest

    # The replay's direct completion path: the gate passes over the whole journal.
    journal = Map.put(run.journal, "digest", ShadowRunner.journal_digest(rows))

    assert {:ok, _run} =
             Ash.update(
               run,
               %{
                 counts: %{n: 2, reproduced: 2, agree: 2, diverge: 0},
                 examples: %{},
                 gate: :pass,
                 gate_reasons: [],
                 complete: true,
                 journal: journal
               },
               action: :complete,
               actor: oban
             )

    # Machinery verifies the candidate: the prepared hash is what the decoder
    # actually loaded, and the promote's staleness check reads it (I3). The
    # shadow's build moved the candidate row to :shadow, so read it again first —
    # the version lock is on the row, not on this test's binding.
    candidate = Ash.get!(Candidate, candidate.id, authorize?: false)
    assert {:ok, _candidate} = Ash.update(candidate, %{}, action: :verify, authorize?: false)

    # I10: the cutover is not machinery's, whatever the evidence says.
    assert {:error, %Ash.Error.Forbidden{}} =
             Ash.update(slot, %{candidate_id: candidate.id}, action: :promote, actor: oban)

    # Nor a tenant's: with everything in place, its administrator and a person holding every
    # right on slots are refused, asked directly or through the verb.
    grants = for right <- [:read, :create, :write], do: {Slot, right, :global}

    for other <- [ctx, member!(ctx, "Broad", grants)] do
      assert {:error, %Ash.Error.Forbidden{}} =
               Ash.update(slot, %{candidate_id: candidate.id},
                 action: :promote,
                 actor: other.actor,
                 tenant: ctx.tenant
               )

      assert {:ok, %{spec: %{inputs: inputs}}} =
               Commands.route("promote #{slot.key} 1", other.actor)

      refute match?(
               {:ok, "Done" <> _},
               Execution.confirm_invocation(inputs.target, inputs.args, inputs.key,
                 actor: other.actor,
                 tenant: ctx.tenant
               )
             )
    end

    assert Ash.get!(Slot, slot.id, authorize?: false).epoch == 0

    # The verb routes as a governed invocation the person confirms.
    assert {:ok, %{spec: %{resource: Invocation, action: :confirm, inputs: inputs}}} =
             Commands.route("promote #{slot.key} 1", person.actor)

    assert inputs.target == Target.name(Slot, :promote)
    assert inputs.args["candidate_id"] == candidate.id

    # The verb asked through Invocation.confirm: approval :confirm is the
    # requester's own confirmation. The person's confirm runs the act as them
    # - the platform operator - and promoted_by_id is
    # them - never as machinery.
    assert {:ok, done} =
             Execution.confirm_invocation(inputs.target, inputs.args, inputs.key,
               actor: person.actor,
               tenant: ctx.tenant
             )

    assert done =~ "Done: Slot.promote"
    slot = Ash.get!(Slot, slot.id, authorize?: false)

    assert slot.epoch == 1
    assert slot.current_candidate_id == candidate.id
    assert slot.shadow_candidate_id == nil

    assert %{status: :active, promoted_by_id: promoted_by} =
             Ash.get!(Candidate, candidate.id, authorize?: false)

    assert promoted_by == person.user.id
  end
end
