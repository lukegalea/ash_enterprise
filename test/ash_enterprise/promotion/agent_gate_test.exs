defmodule AshEnterprise.Promotion.AgentGateTest do
  @moduledoc """
  The `agent.gate` slot (ADR 0102, W5 PR C): the gate file in force is the
  current candidate at open, a `GateCallOutcome` create lands a seam row, a
  confirmed `GateProposal` proposes a candidate whose shadow replay
  reproduces the recorded outcomes, promote waits for the Queue approval and
  writes the landing Attention entry (rollback symmetric, purge soft), and an
  unknown ask routes to attention without being coerced. SYNTHETIC data only.
  """

  # Serial: the agent.gate slot is a global tenant-less row keyed to one
  # key, and AshPromotion.Pointer caches its pointer in :persistent_term.
  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures

  require Ash.Query

  alias AshEnterprise.Attention
  alias AshEnterprise.Platform.SystemActor

  alias AshEnterprise.Promotion.{
    AgentGate,
    AttentionEntry,
    Candidate,
    Refused,
    SeamRow,
    ShadowRun,
    Slot
  }

  alias AshEnterprise.SystemOne.{GateCallOutcome, GateProposal}
  alias AshPromotion.ShadowRunner

  @key "agent.gate"
  @gate_path "priv/decisions/agent_gate_rules.dmn"

  setup do
    AshPromotion.Pointer.drop(@key)
    on_exit(fn -> AshPromotion.Pointer.drop(@key) end)

    ctx = tenant!(operator?: true)
    slot = AgentGate.ensure!()
    %{ctx: ctx, admin: ctx, tenant: ctx.tenant, slot: Ash.get!(Slot, slot.id, authorize?: false)}
  end

  test "the slot opens with the gate file in force as current and the attention residual route",
       %{slot: slot} do
    assert AgentGate.ensure!().id == slot.id
    assert slot.key == @key
    assert slot.epoch == 0
    assert slot.residual_route == %{"kind" => "attention", "target" => "gate review"}
    assert slot.journal == %{"record" => true, "sample" => 1.0, "max_rows" => 5000}
    assert slot.current_candidate_id

    candidate = Ash.get!(Candidate, slot.current_candidate_id, authorize?: false)
    assert candidate.sequence == 1
    assert candidate.kind == :rule
    assert candidate.status == :active
    assert candidate.decoder == AshEnterprise.Promotion.DmnDecoder

    assert candidate.decoder_opts == %{
             "library" => "ash_decisions",
             "compare" => "matched_rules"
           }

    assert candidate.artifact["type"] == "decision"
    assert candidate.artifact["key"] == "agent_gate_rules"
    assert candidate.artifact["content_hash"] == AgentGate.in_force_hash()
    assert candidate.artifact["version"] == AgentGate.in_force_hash()
    assert candidate.artifact["locator"]["path"] == @gate_path
    assert candidate.prepared_hash == candidate.artifact["content_hash"]

    assert {:ok, prepared} = AshPromotion.Kind.prepare(candidate, %{})

    assert AshEnterprise.Promotion.DmnDecoder.prepared_digest(prepared, %{}) ==
             candidate.artifact["content_hash"]
  end

  test "a GateCallOutcome create lands a seam row with the request and the table's verdict",
       %{slot: slot, tenant: tenant} do
    outcome = record_outcome!(tenant, %{tool: "edit", path: "AGENTS.md"})

    assert [row] = seam_rows(slot)
    assert row.request_id == outcome.id
    assert row.candidate_id == slot.current_candidate_id
    assert row.epoch == slot.epoch
    assert row.seq == 1

    assert row.request == %{
             "tool" => "edit",
             "command" => "",
             "path" => "AGENTS.md",
             "repo_kind" => "first_party"
           }

    assert row.result == %{
             "status" => "answered",
             "value" => %{"decision" => "ask", "rule_id" => "ae_agents_md"}
           }

    # A deferred call is an unknown in the journal, never coerced.
    deferred =
      record_outcome!(tenant, %{
        tool: "read",
        path: "README.md",
        table_decision: :defer,
        rule_id: "ae_no_rule"
      })

    rows = seam_rows(slot)
    assert Enum.map(rows, & &1.seq) == [1, 2]
    row = Enum.find(rows, &(&1.request_id == deferred.id))
    assert row.result == %{"status" => "unknown", "value" => nil}
  end

  test "a confirmed GateProposal proposes a candidate and the shadow replay reproduces the seam",
       %{slot: slot, admin: admin, tenant: tenant} do
    record_outcome!(tenant, %{tool: "edit", path: "AGENTS.md"})

    record_outcome!(tenant, %{
      tool: "bash",
      command_input: "mix ecto.drop",
      path: "",
      table_decision: :deny,
      rule_id: "ae_ecto_drop_shared",
      settled: :refused
    })

    assert length(seam_rows(slot)) == 2

    xml = File.read!(@gate_path)
    proposal = proposal!(tenant, xml)
    assert proposal.status == :proposed
    assert confirm!(proposal, admin, tenant).status == :confirmed

    candidates =
      Candidate
      |> Ash.Query.filter(slot_id == ^slot.id)
      |> Ash.read!(authorize?: false)
      |> Enum.sort_by(& &1.sequence)

    assert length(candidates) == 2
    candidate = List.last(candidates)
    assert candidate.sequence == 2
    assert candidate.kind == :rule
    assert candidate.status == :draft
    assert candidate.artifact["content_hash"] == proposal.content_hash
    assert candidate.artifact["locator"]["xml"] == xml
    assert candidate.proposal["resource"] == "AshEnterprise.SystemOne.GateProposal"
    assert candidate.proposal["id"] == proposal.id
    assert candidate.proposal["digest"] == proposal.content_hash
    assert candidate.proposal["tenant"] == tenant

    assert {:ok, verified} = Ash.update(candidate, %{}, action: :verify, authorize?: false)
    assert verified.prepared_hash == verified.artifact["content_hash"]

    slot = Ash.get!(Slot, slot.id, authorize?: false)

    assert {:ok, shadowed} =
             Ash.update(slot, %{candidate_id: verified.id},
               action: :build_shadow,
               actor: SystemActor.oban()
             )

    assert shadowed.shadow_candidate_id == verified.id

    run = Ash.get!(ShadowRun, shadowed.shadow_run_id, authorize?: false)
    assert run.journal["n"] == 2
    assert {:ok, done} = ShadowRunner.replay(run)
    assert done.complete == true
    assert done.gate == :pass
    assert done.counts["n"] == 2
    assert done.counts["unreproducible"] == 0
    assert done.counts["diverge"] == 0
    assert done.counts["agree"] == 2
  end

  test "promote is refused until the Queue approval is recorded, then epoch 1; rollback and purge follow",
       %{slot: slot, admin: admin, tenant: tenant} do
    record_outcome!(tenant, %{tool: "edit", path: "AGENTS.md"})
    proposal = proposal!(tenant, File.read!(@gate_path))
    candidate = shadowed_candidate!(slot, proposal, tenant)
    slot = Ash.get!(Slot, slot.id, authorize?: false)

    assert {:error, error} =
             Ash.update(
               slot,
               %{candidate_id: candidate.id, promoted_by_id: admin.user.id},
               action: :promote,
               actor: admin.actor,
               tenant: tenant
             )

    assert {:not_approved, :proposed} = Refused.reason(error)

    # The Queue approval: the person confirms the GateProposal. The candidate
    # is already linked, so the confirm is idempotent and files no duplicate.
    assert confirm!(proposal, admin, tenant).status == :confirmed

    candidates =
      Candidate
      |> Ash.Query.filter(slot_id == ^slot.id)
      |> Ash.read!(authorize?: false)

    assert Enum.count(candidates, &(&1.proposal["id"] == proposal.id)) == 1

    slot = Ash.get!(Slot, slot.id, authorize?: false)
    previous_id = slot.current_candidate_id

    assert {:ok, promoted} =
             Ash.update(
               slot,
               %{candidate_id: candidate.id, promoted_by_id: admin.user.id},
               action: :promote,
               actor: admin.actor,
               tenant: tenant
             )

    assert promoted.epoch == 1
    assert promoted.current_candidate_id == candidate.id
    assert promoted.retired_candidate_id == previous_id
    assert promoted.shadow_candidate_id == nil

    assert Ash.get!(Candidate, candidate.id, authorize?: false).status == :active
    retired = Ash.get!(Candidate, previous_id, authorize?: false)
    assert retired.status == :retired

    entry = landing_entry!(slot.id, :landing)
    assert entry.candidate_id == candidate.id
    assert entry.digest == candidate.artifact["content_hash"]
    assert entry.path == @gate_path
    assert entry.slot_key == @key

    {:ok, items} = Attention.items(:all, actor: admin.actor, tenant: tenant)
    item = Enum.find(items, &(&1.id == "promotion:#{entry.id}"))
    assert item
    assert item.source == :promotion
    assert item.title =~ candidate.artifact["content_hash"]
    assert item.title =~ "landing PR"

    # Rollback reopens the previous file version by PR, symmetrically.
    slot = Ash.get!(Slot, promoted.id, authorize?: false)

    assert {:ok, rolled} =
             Ash.update(slot, %{}, action: :rollback, actor: admin.actor, tenant: tenant)

    assert rolled.epoch == 2
    assert rolled.current_candidate_id == previous_id
    assert rolled.retired_candidate_id == candidate.id

    rollback_entry = landing_entry!(slot.id, :rollback)
    assert rollback_entry.digest == retired.artifact["content_hash"]
    assert rollback_entry.path == @gate_path

    # Purge is refused while the retired candidate is in flight, then releases it.
    slot = Ash.get!(Slot, rolled.id, authorize?: false)
    AshPromotion.Counters.enter(candidate.id)

    try do
      assert {:error, error} =
               Ash.update(slot, %{}, action: :purge_now, actor: admin.actor, tenant: tenant)

      assert {:in_flight, 1} = Refused.reason(error)
      assert Ash.get!(Slot, slot.id, authorize?: false).retired_candidate_id == candidate.id
      assert Ash.get!(Candidate, candidate.id, authorize?: false).status == :retired
    after
      AshPromotion.Counters.leave(candidate.id)
    end

    slot = Ash.get!(Slot, rolled.id, authorize?: false)

    assert {:ok, _slot} =
             Ash.update(slot, %{}, action: :purge_now, actor: admin.actor, tenant: tenant)

    purged = Ash.get!(Slot, slot.id, authorize?: false)
    assert purged.retired_candidate_id == nil
    assert Ash.get!(Candidate, candidate.id, authorize?: false).status == :released
    assert AgentGate.unreconciled(candidate) == {:unknown, :outcome_epoch_not_recorded}
  end

  test "an unknown ask routes to attention and raises an entry without coercing the unknown",
       %{slot: slot, admin: admin, tenant: tenant} do
    request = %{
      "tool" => "read",
      "command" => "",
      "path" => "README.md",
      "repo_kind" => "first_party"
    }

    assert {:ok, result} = AshPromotion.ask(@key, request)
    assert result.status == :unknown
    assert is_nil(result.value)

    assert %{"kind" => "attention", "target" => "gate review"} = result.residual

    entry =
      AttentionEntry
      |> Ash.Query.filter(kind == :residual_unknown and slot_id == ^slot.id)
      |> Ash.read_one!(authorize?: false)

    assert entry.slot_key == @key
    assert entry.request_id == result.request_id
    assert entry.target == "gate review"

    {:ok, items} = Attention.items(:all, actor: admin.actor, tenant: tenant)
    item = Enum.find(items, &(&1.id == "promotion:#{entry.id}"))
    assert item
    assert item.source == :promotion
    assert item.title =~ "gate review"
    assert item.title =~ result.request_id
  end

  # -- fixtures ---------------------------------------------------------------

  defp record_outcome!(tenant, attrs) do
    n = System.unique_integer([:positive])

    Ash.create!(
      GateCallOutcome,
      %{
        request_digest: "sha256:synthetic-#{n}",
        tool: "edit",
        command_input: "",
        path: "AGENTS.md",
        repo_kind: :first_party,
        session_ref: "session-#{n}",
        table_decision: :ask,
        rule_id: "ae_agents_md",
        settled: :approved,
        run_digest: "manual",
        recorded_by: "test"
      }
      |> Map.merge(attrs),
      action: :record,
      actor: SystemActor.process(),
      tenant: tenant
    )
  end

  defp proposal!(tenant, xml) do
    Ash.create!(
      GateProposal,
      %{
        base_digest: "sha256:synthetic-base",
        xml: xml,
        corpus_digest: "sha256:synthetic-corpus",
        held_out: %{},
        proposer: "test",
        search_seed: 1,
        search_stats: %{},
        scores: %{}
      },
      action: :propose,
      authorize?: false,
      tenant: tenant
    )
  end

  defp confirm!(proposal, admin, tenant) do
    proposal
    |> Ash.Changeset.for_update(:confirm, %{}, tenant: tenant, actor: admin.actor)
    |> Ash.update!()
  end

  defp seam_rows(slot) do
    SeamRow
    |> Ash.Query.filter(slot_id == ^slot.id)
    |> Ash.Query.sort(epoch: :asc, seq: :asc)
    |> Ash.read!(authorize?: false)
  end

  # A candidate linked to `proposal`, put in `:shadow` with a complete passing
  # ShadowRun over the slot's recorded seam, and the slot's shadow pointer
  # seated — the fixture state the promote validations read.
  defp shadowed_candidate!(slot, proposal, tenant) do
    artifact = AgentGate.artifact_for_proposal(proposal)

    candidate =
      Ash.create!(
        Candidate,
        %{
          slot_id: slot.id,
          kind: :rule,
          artifact: artifact,
          claim: :equivalent,
          decoder: AshEnterprise.Promotion.DmnDecoder,
          decoder_opts: AgentGate.decoder_opts(),
          proposal: %{
            "resource" => "AshEnterprise.SystemOne.GateProposal",
            "id" => proposal.id,
            "digest" => proposal.content_hash,
            "tenant" => tenant
          },
          parent_candidate_id: slot.current_candidate_id,
          needs: [],
          acceptance: %{"diverge_max" => 0, "min_cases" => 1}
        },
        action: :propose,
        authorize?: false
      )

    candidate =
      Ash.Seed.update!(candidate, %{
        status: :shadow,
        prepared_hash: artifact["content_hash"]
      })

    rows = seam_rows(slot)
    first = List.first(rows)
    last = List.last(rows)

    bounds = %{
      "from_epoch" => first.epoch,
      "from_seq" => first.seq,
      "to_epoch" => last.epoch,
      "to_seq" => last.seq,
      "n" => length(rows)
    }

    run =
      Ash.create!(
        ShadowRun,
        %{
          slot_id: slot.id,
          candidate_id: candidate.id,
          candidate_hash: artifact["content_hash"],
          contract_digest: slot.contract_digest,
          journal: bounds,
          mode: :replay
        },
        action: :start,
        authorize?: false
      )

    run =
      Ash.update!(
        run,
        %{
          counts: %{
            n: length(rows),
            reproduced: length(rows),
            agree: length(rows),
            diverge: 0,
            unknown_current: 0,
            unknown_candidate: 0,
            unreproducible: 0,
            errored: 0
          },
          examples: %{},
          gate: :pass,
          gate_reasons: [],
          complete: true,
          journal: Map.put(bounds, "digest", ShadowRunner.journal_digest(rows))
        },
        action: :complete,
        authorize?: false
      )

    slot = Ash.get!(Slot, slot.id, authorize?: false)
    Ash.Seed.update!(slot, %{shadow_candidate_id: candidate.id, shadow_run_id: run.id})
    candidate
  end

  defp landing_entry!(slot_id, kind) do
    AttentionEntry
    |> Ash.Query.filter(kind == ^kind and slot_id == ^slot_id)
    |> Ash.Query.sort(raised_at: :desc)
    |> Ash.read_one!(authorize?: false)
  end
end
