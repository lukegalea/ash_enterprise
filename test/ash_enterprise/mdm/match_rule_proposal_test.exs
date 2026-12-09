defmodule AshEnterprise.Mdm.MatchRuleProposalTest do
  @moduledoc """
  S1-84: match-rule proposals from steward verdicts (ADR 0047: only a person
  adopts). A proposal holds a draft successor rule set learned by
  `AshMdm.Tuning`, replayed over the past verdicts through the tenant's band
  table before anyone can act on it; activating it is a person's act that goes
  through ash_mdm's own activation, and a proposal whose rule set has moved on
  cannot be activated.

  S1-108: the weights are learned from the tune side of a deterministic split
  of the verdicts and measured on the held-out side only; too few held-out
  verdicts is recorded as insufficient evidence, never a lift. The fixtures
  choose candidate ids by the side of the split they fall on, so every count is
  exact.
  """

  use AshEnterprise.DataCase, async: false

  require Ash.Query

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  alias AshEnterprise.Mdm

  alias AshEnterprise.Mdm.{
    Banding,
    MatchCandidate,
    MatchReplay,
    MatchRuleProposal,
    MatchRuleSet
  }

  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshMdm.Tuning.Split

  @golden "AshEnterprise.Canonical.Person"

  @rules [
    %{"name" => "email_exact", "kind" => "exact", "fields" => ["email"], "weight" => 1.0},
    %{
      "name" => "name_fuzzy",
      "kind" => "fuzzy",
      "field" => "name",
      "algorithm" => "jaro",
      "weight" => 1.0
    }
  ]

  setup do
    AshEnterprise.Process.Resolver.forget_platform_tenant()
    on_exit(&AshEnterprise.Process.Resolver.forget_platform_tenant/0)

    Banding.publish_seed_bands!(Seeder.seed_platform_organization().id)

    admin = tenant!()
    %{admin: admin, base: active_rule_set!(admin)}
  end

  defp active_rule_set!(admin) do
    MatchRuleSet
    |> Ash.Changeset.for_create(
      :draft,
      %{golden_resource: @golden, rules: @rules, survivorship: %{"default" => "non_null"}},
      tenant: admin.tenant,
      authorize?: false
    )
    |> Ash.create!()
    |> Ash.Changeset.for_update(:activate, %{}, tenant: admin.tenant, actor: admin.actor)
    |> Ash.update!()
  end

  # A fresh candidate id on `side` of the verdict split.
  defp id_on(side),
    do:
      Stream.repeatedly(&Ash.UUID.generate/0)
      |> Enum.find(&(Split.side(&1, MatchReplay.split_options()) == side))

  # Decided pairs, as a steward's confirm or reject leaves them, on the given
  # side of the split. Seeded: the verdict machinery (merges, ledger rows) is
  # its own tests' subject.
  defp decided!(admin, side, spec) do
    for {status, email, name, count} <- spec, _ <- 1..count do
      Ash.Seed.seed!(
        MatchCandidate,
        %{
          id: id_on(side),
          organization_id: admin.tenant,
          staged_record_id: Ash.UUID.generate(),
          golden_resource: @golden,
          golden_id: Ash.UUID.generate(),
          score: Decimal.new("0.7"),
          band: :review,
          status: status,
          explanation: %{
            "email_exact" => %{"w" => "1.0", "c" => email},
            "name_fuzzy" => %{"w" => "1.0", "c" => name}
          }
        },
        tenant: admin.tenant
      )
    end
  end

  # Tuned on: the confirms always agree on the email and half on the name;
  # the rejects never on the email and mostly on the name.
  defp tune_history!(admin) do
    decided!(admin, :tune, [
      {:confirmed, "1", "1", 6},
      {:confirmed, "1", "0.5", 6},
      {:rejected, "0", "1", 8},
      {:rejected, "0", "0", 4}
    ])
  end

  # Held out: the same shape, 6 confirms and 5 rejects.
  defp held_out_history!(admin) do
    decided!(admin, :held_out, [
      {:confirmed, "1", "1", 3},
      {:confirmed, "1", "0.5", 3},
      {:rejected, "0", "1", 3},
      {:rejected, "0", "0", 2}
    ])
  end

  # Both sides, and one pair scored by rules this rule set does not have.
  defp history!(admin) do
    tune = tune_history!(admin)
    held_out = held_out_history!(admin)

    Ash.Seed.seed!(
      MatchCandidate,
      %{
        id: id_on(:tune),
        organization_id: admin.tenant,
        staged_record_id: Ash.UUID.generate(),
        golden_resource: @golden,
        golden_id: Ash.UUID.generate(),
        score: Decimal.new("0.9"),
        status: :confirmed,
        explanation: %{"rules" => [%{"rule" => "email_exact", "score" => "1.0"}]}
      },
      tenant: admin.tenant
    )

    %{tune: tune, held_out: held_out}
  end

  defp digest(candidates) do
    ids = candidates |> Enum.map(& &1.id) |> Enum.sort() |> Enum.join("\n")
    :sha256 |> :crypto.hash(ids) |> Base.encode16(case: :lower)
  end

  defp propose!(admin) do
    Mdm.propose_match_rules!(@golden, actor: SystemActor.proposer(), tenant: admin.tenant)
  end

  defp rule_set(id, admin),
    do: Ash.get!(MatchRuleSet, id, tenant: admin.tenant, authorize?: false)

  defp reload(proposal, admin),
    do: Ash.get!(MatchRuleProposal, proposal.id, tenant: admin.tenant, authorize?: false)

  describe "propose" do
    test "learns from the tune verdicts and measures on the held-out ones, with exact counts",
         %{admin: admin, base: base} do
      history = history!(admin)
      proposal = propose!(admin)

      assert proposal.status == :proposed
      assert proposal.base_rule_set_id == base.id

      # What would change: every replayed verdict, on both sides of the split.
      assert Map.take(
               proposal.replay,
               ~w(verdicts replayed skipped changed toward_admit toward_omit flips)
             ) ==
               %{
                 "verdicts" => 36,
                 "replayed" => 35,
                 "skipped" => 1,
                 "changed" => 20,
                 "toward_admit" => 9,
                 "toward_omit" => 11,
                 "flips" => 0
               }

      # The measure: the held-out verdicts only.
      held = proposal.replay["held_out"]
      assert {proposal.held_out_n, proposal.held_out_evidence} == {11, :sufficient}
      assert {held["replayed"], held["minimum"], held["evidence"]} == {11, 10, "sufficient"}

      assert held["before"] == %{
               "admit" => 3,
               "review" => 6,
               "omit" => 2,
               "agree" => 5,
               "disagree" => 0,
               "precision" => "1.0000",
               "recall" => "0.5000"
             }

      assert held["after"]["recall"] == "1.0000"
      assert held["lift"] == %{"precision" => "0.0000", "recall" => "0.5000"}
      refute Map.has_key?(proposal.replay, "before")

      # The split it used, and what fell on each side.
      assert %{
               "seed" => "ash_enterprise.mdm.verdict_split.v1",
               "tune_percent" => 70,
               "held_out_percent" => 30,
               "minimum_held_out" => 10,
               "tune" => 24,
               "held_out" => 11
             } = proposal.replay["split"]

      assert proposal.replay["split"]["held_out_digest"] == digest(history.held_out)

      # Tuning saw only the tune side: 12 confirms and 12 rejects per rule, of
      # the 18 and 17 there are.
      assert Enum.map(proposal.tuning, &{&1["rule"], &1["matches"], &1["non_matches"]}) == [
               {"email_exact", 12, 12},
               {"name_fuzzy", 12, 12}
             ]

      assert proposal.verdicts_digest == digest(history.tune)

      assert length(proposal.changed_pairs) == 20
      assert Enum.count(proposal.changed_pairs, &(&1["set"] == "held_out")) == 6
      assert proposal.flips == 0

      assert Enum.map(proposal.tuning, &{&1["rule"], &1["status"], &1["weight_after"]}) == [
               {"email_exact", "proposed", 4.6439},
               {"name_fuzzy", "floored", 0.01}
             ]

      # The proposed rules are a draft successor, and nothing changes matching yet.
      draft = rule_set(proposal.rule_set_id, admin)
      assert {draft.status, draft.version, draft.root_id} == {:draft, 2, base.root_id || base.id}
      assert Enum.map(draft.rules, & &1["weight"]) == [4.6439, 0.01]
      assert rule_set(base.id, admin).status == :active

      # The replay banded through the table the tenant bands with, and recorded no evaluation.
      assert {:ok, table} = Banding.definition(admin.tenant)
      assert proposal.band_table_id == table.id

      loaded =
        Ash.load!(proposal, [:flagged, :replay_summary], tenant: admin.tenant, authorize?: false)

      refute loaded.flagged

      assert loaded.replay_summary =~
               "35 of 36 steward verdicts replayed (1 scored by other rules)"

      assert loaded.replay_summary =~ "20 would change band: 9 toward admit, 11 toward omit"
      assert loaded.replay_summary =~ "Learned from 24 tune verdicts; 11 held out (70/30 split"
      assert loaded.replay_summary =~ "Measured on 11 held-out verdicts (minimum 10)"
      assert loaded.replay_summary =~ "Proposed rules: 6 admit, 0 review, 5 omit"
      assert loaded.replay_summary =~ "Lift on held-out: precision +0.0000, recall +0.5000"
    end

    test "flags a proposal that would undo a steward-confirmed match", %{admin: admin} do
      history!(admin)
      # Two held-out confirms the email disagrees on: a steward matched them on the name.
      flipped = decided!(admin, :held_out, [{:confirmed, "0", "1", 2}])

      proposal = propose!(admin)

      assert {proposal.flips, proposal.replay["changed"]} == {2, 22}

      assert proposal.changed_pairs
             |> Enum.filter(& &1["flip"])
             |> Enum.map(
               &{&1["candidate_id"], &1["set"], &1["verdict"], &1["before"], &1["after"]}
             )
             |> Enum.sort() ==
               flipped
               |> Enum.map(&{&1.id, "held_out", "match", "review", "omit"})
               |> Enum.sort()

      assert proposal.replay["held_out"]["after"]["disagree"] == 2
      assert Ash.load!(proposal, :flagged, tenant: admin.tenant, authorize?: false).flagged
    end

    test "too few held-out verdicts is insufficient evidence, never a lift", %{admin: admin} do
      tune_history!(admin)
      decided!(admin, :held_out, [{:confirmed, "1", "1", 2}, {:rejected, "0", "0", 2}])

      proposal = propose!(admin)

      assert {proposal.held_out_n, proposal.held_out_evidence} == {4, :insufficient}

      assert Map.take(
               proposal.replay["held_out"],
               ~w(replayed minimum evidence before after lift)
             ) ==
               %{
                 "replayed" => 4,
                 "minimum" => 10,
                 "evidence" => "insufficient",
                 "before" => nil,
                 "after" => nil,
                 "lift" => nil
               }

      summary =
        Ash.load!(proposal, :replay_summary, tenant: admin.tenant, authorize?: false).replay_summary

      assert summary =~
               "Insufficient held-out evidence: 4 held-out verdicts replayed, 10 needed; " <>
                 "no precision, recall or lift is reported"

      refute summary =~ "precision 1"
      refute summary =~ "Lift on held-out"

      # The lift informs the person; it does not gate them.
      assert Mdm.activate_match_rule_proposal!(proposal, actor: admin.actor, tenant: admin.tenant).status ==
               :activated
    end

    test "cannot learn from the verdicts it would be scored on", %{admin: admin} do
      # Every verdict is held out: nothing is left to tune on, so no weight moves.
      decided!(admin, :held_out, [
        {:confirmed, "1", "1", 12},
        {:rejected, "0", "1", 12}
      ])

      assert {:error, %Ash.Error.Invalid{} = error} =
               Mdm.propose_match_rules(@golden,
                 actor: SystemActor.proposer(),
                 tenant: admin.tenant
               )

      assert Exception.message(error) =~ "no rule earned a new weight"
      assert Ash.read!(MatchRuleProposal, tenant: admin.tenant, authorize?: false) == []
    end

    test "an empty verdict history proposes nothing", %{admin: admin, base: base} do
      assert {:error, %Ash.Error.Invalid{} = error} =
               Mdm.propose_match_rules(@golden,
                 actor: SystemActor.proposer(),
                 tenant: admin.tenant
               )

      assert Exception.message(error) =~ "no rule earned a new weight"
      assert Ash.read!(MatchRuleProposal, tenant: admin.tenant, authorize?: false) == []

      assert Ash.read!(MatchRuleSet, tenant: admin.tenant, authorize?: false)
             |> Enum.map(& &1.id) == [base.id]
    end

    test "is refused when no rule earned a new weight", %{admin: admin} do
      decided!(admin, :tune, [{:confirmed, "1", "1", 3}, {:rejected, "0", "0", 3}])

      assert {:error, %Ash.Error.Invalid{} = error} =
               Mdm.propose_match_rules(@golden,
                 actor: SystemActor.proposer(),
                 tenant: admin.tenant
               )

      assert Exception.message(error) =~ "no rule earned a new weight"
      assert Ash.read!(MatchRuleProposal, tenant: admin.tenant, authorize?: false) == []
    end
  end

  describe "activate" do
    test "a person activates it, which versions the rule set", %{admin: admin, base: base} do
      history!(admin)
      proposal = propose!(admin)

      activated =
        Mdm.activate_match_rule_proposal!(proposal, actor: admin.actor, tenant: admin.tenant)

      assert activated.status == :activated
      assert rule_set(proposal.rule_set_id, admin).status == :active
      assert rule_set(base.id, admin).status == :retired
    end

    test "a non-person actor cannot activate it", %{admin: admin, base: base} do
      history!(admin)
      proposal = propose!(admin)

      for actor <- [SystemActor.system(), SystemActor.proposer(), SystemActor.ai()] do
        assert {:error, %Ash.Error.Forbidden{}} =
                 Mdm.activate_match_rule_proposal(proposal, actor: actor, tenant: admin.tenant)
      end

      assert reload(proposal, admin).status == :proposed
      assert rule_set(proposal.rule_set_id, admin).status == :draft
      assert rule_set(base.id, admin).status == :active
    end

    test "a person without the grant cannot activate it", %{admin: admin} do
      history!(admin)
      proposal = propose!(admin)
      reader = member!(admin, "Proposal reader", [{MatchRuleProposal, :read, :global}])

      assert {:error, %Ash.Error.Forbidden{}} =
               Mdm.activate_match_rule_proposal(proposal,
                 actor: reader.actor,
                 tenant: admin.tenant
               )

      assert rule_set(proposal.rule_set_id, admin).status == :draft
    end

    test "a stale proposal cannot be activated", %{admin: admin, base: base} do
      history!(admin)
      first = propose!(admin)
      second = propose!(admin)

      Mdm.activate_match_rule_proposal!(first, actor: admin.actor, tenant: admin.tenant)

      assert {:error, %Ash.Error.Invalid{} = error} =
               Mdm.activate_match_rule_proposal(second, actor: admin.actor, tenant: admin.tenant)

      assert Exception.message(error) =~ "no longer active"
      assert reload(second, admin).status == :proposed
      assert rule_set(second.rule_set_id, admin).status == :draft
      assert rule_set(first.rule_set_id, admin).status == :active
      assert rule_set(base.id, admin).status == :retired
    end

    test "a person rejects it and the active rules stay", %{admin: admin, base: base} do
      history!(admin)
      proposal = propose!(admin)

      rejected =
        Mdm.reject_match_rule_proposal!(proposal, actor: admin.actor, tenant: admin.tenant)

      assert rejected.status == :rejected
      assert rule_set(base.id, admin).status == :active

      assert {:error, %Ash.Error.Invalid{}} =
               Mdm.activate_match_rule_proposal(rejected,
                 actor: admin.actor,
                 tenant: admin.tenant
               )
    end

    # --- Gate 0: the disjoint held-out replay (ADR 0047 §7) ---------------------

    test "a deterministic holdout proposal trains on optimise and replays on held-out", %{
      admin: admin,
      base: base
    } do
      history!(admin)
      # Tuning needs at least ten match and ten non-match observations to move
      # a weight, so the history grows past the carve-out.
      decided!(admin, [{:confirmed, "1", "1", 30}, {:rejected, "0", "0", 30}])

      proposal =
        Mdm.propose_match_rules!(@golden, %{split_mode: :deterministic_holdout},
          actor: SystemActor.proposer(),
          tenant: admin.tenant
        )

      summary = reload(proposal, admin).replay

      assert summary["split_mode"] == "disjoint_held_out"
      assert summary["disjoint"] == true
      # Every comparable verdict sits in exactly one split.
      assert summary["optimise_count"] + summary["held_out_count"] == 84
      assert summary["optimise_count"] > 0
      assert summary["held_out_count"] > 0

      assert summary["optimise_digest"] != summary["held_out_digest"]
      assert String.starts_with?(summary["optimise_digest"], "sha256:")
      assert String.starts_with?(summary["held_out_digest"], "sha256:")
      # The counts describe the held-out split only, and the digests were
      # carried from the splits that produced them.
      assert summary["verdicts"] == summary["held_out_count"]

      # Weights were learned from the optimise split only: a different draw
      # (a different tenant salt) still yields a proposal, but the held-out
      # replay is what the proposal carries.
      assert reload(proposal, admin).verdicts_digest != nil
      assert rule_set(base.id, admin).status == :active
    end

    test "an explicit held_out_ids split is honoured and disjoint", %{admin: admin} do
      history!(admin)

      # One more comparable, confirmed pair, held out by its own id.
      held_out_candidate =
        Ash.Seed.seed!(
          MatchCandidate,
          %{
            organization_id: admin.tenant,
            staged_record_id: Ash.UUID.generate(),
            golden_resource: @golden,
            golden_id: Ash.UUID.generate(),
            score: Decimal.new("0.7"),
            band: :review,
            status: :confirmed,
            explanation: %{
              "email_exact" => %{"w" => "1.0", "c" => "1"},
              "name_fuzzy" => %{"w" => "1.0", "c" => "1"}
            }
          },
          tenant: admin.tenant
        )

      held_out = [held_out_candidate.id]

      proposal =
        Mdm.propose_match_rules!(@golden, %{held_out_ids: held_out},
          actor: SystemActor.proposer(),
          tenant: admin.tenant
        )

      summary = reload(proposal, admin).replay

      assert summary["split_mode"] == "disjoint_held_out"
      assert summary["held_out_count"] == 1
      assert summary["optimise_count"] == 24
      assert summary["held_out_digest"] == AshEnterprise.SystemOne.Splits.split_digest(held_out)
    end

    test "a holdout proposal without enough comparable verdicts is refused", %{admin: admin} do
      # Only one comparable verdict: no disjoint split can carve it.
      decided!(admin, [{:confirmed, "1", "1", 1}])

      assert {:error, %Ash.Error.Invalid{} = error} =
               Mdm.propose_match_rules(@golden, %{split_mode: :deterministic_holdout},
                 actor: SystemActor.proposer(),
                 tenant: admin.tenant
               )

      assert Exception.message(error) =~ "disjoint optimise/held-out split"
    end
  end
end
