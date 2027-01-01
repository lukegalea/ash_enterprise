defmodule AshEnterprise.Promotion.DifferTest do
  @moduledoc """
  The candidate differ (`AshEnterprise.Promotion.Differ`): the same kind is
  compared by meaning — what the artifact names, the claim, the decoder and its
  options, the acceptance gate — and a kind move is the one sentence that view
  cannot express, with the contract question answered from the shadow runs each
  side was measured under. SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: true

  alias AshEnterprise.Promotion.{Candidate, Differ, ShadowRun, Slot}
  alias AshEnterprise.SystemOne.FilterProposal
  alias AshVersions.Change

  setup do
    ctx = AshEnterprise.Test.DailyFixtures.tenant!()

    slot =
      Ash.create!(Slot, %{key: "differ.slot", contract: %{"input" => %{}, "output" => "string"}},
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
            "content_hash" => "SYNTHETIC: differ candidate digest",
            "locator" => %{}
          },
          claim: :equivalent,
          proposal: %{
            "resource" => "AshEnterprise.SystemOne.FilterProposal",
            "id" => proposal.id,
            "tenant" => ctx.tenant
          }
        },
        action: :propose,
        authorize?: false
      )

    %{slot: slot, candidate: candidate, tenant: ctx.tenant}
  end

  describe "the same kind" do
    test "the artifact's moves are named, not hidden behind the hash" do
      old = candidate(:rule, 1, "SYNTHETIC: one", %{"bundle_json" => "a"})
      new = candidate(:rule, 2, "SYNTHETIC: two", %{"bundle_json" => "b"})

      assert {:ok, changes} = Differ.diff(old, new, [])

      assert Enum.all?(changes, &(&1.aspect == :artifact))

      moved =
        Enum.find(changes, &(&1.kind == :changed and &1.subject == "content_hash"))

      assert %Change{option: nil, from: "SYNTHETIC: one", to: "SYNTHETIC: two"} = moved

      assert Enum.any?(changes, &(&1.subject == "version" and &1.from == 1 and &1.to == 2))
      assert Enum.any?(changes, &(&1.subject == "locator" and &1.option == "bundle_json"))
    end

    test "a claim's move, and a decoder's, are the changes they are" do
      old = struct(candidate(:rule, 1, "d", %{}), claim: :equivalent, decoder: nil)

      new =
        struct(candidate(:rule, 1, "d", %{}), claim: :improves, decoder: AshPromotion.Kind.Rule)

      assert {:ok, changes} = Differ.diff(old, new, [])

      assert %Change{aspect: :claim, kind: :changed, from: :equivalent, to: :improves} =
               Enum.find(changes, &(&1.aspect == :claim))

      assert %Change{aspect: :decoder, kind: :changed, from: nil, to: _module} =
               Enum.find(changes, &(&1.aspect == :decoder))
    end
  end

  describe "a kind move" do
    test "the one sentence, with the contract unknown where nothing measured it", %{slot: _slot} do
      old = candidate(:rule, 1, "SYNTHETIC: rule digest", %{})
      new = candidate(:beam, 1, "SYNTHETIC: beam digest", %{})
      assert {:ok, changes} = Differ.diff(old, new, [])

      assert %Change{aspect: :kind, kind: :changed, option: "contract equal?"} =
               move =
               Enum.find(changes, &(&1.aspect == :kind))

      assert move.from == "rule"
      assert move.to =~ ~r/beam — contract equal\? unknown/
    end

    test "the contract question is answered from each side's newest complete shadow run", ctx do
      old = candidate(:rule, 1, "SYNTHETIC: rule digest", %{})
      new = candidate(:fpga, 1, "SYNTHETIC: fpga digest", %{})

      slot_id = Ash.UUID.generate()

      measured(ctx, old, "SYNTHETIC: contract digest")
      measured(ctx, new, "ANOTHER: contract digest")

      assert {:ok, changes} = Differ.diff(old, new, [])
      assert move = Enum.find(changes, &(&1.aspect == :kind))
      assert move.to =~ ~r/contract equal\? no/

      # Measured under the same digest: yes.
      measured(ctx, new, "SYNTHETIC: contract digest")

      assert {:ok, changes} = Differ.diff(old, new, [])
      assert move = Enum.find(changes, &(&1.aspect == :kind))
      assert move.to =~ ~r/contract equal\? yes/
    end
  end

  # A complete shadow run, keyed to a real candidate's hash under a contract
  # digest (the run opens with `:start`; the replay's direct completion path
  # completes it). Each measurement proposes its own candidate row: the run's
  # identity is the candidate, and the Differ reads runs by the candidate hash.
  defp measured(ctx, candidate, contract_digest) do
    proposal = synthetic_proposal(ctx)

    row =
      Ash.create!(
        Candidate,
        %{
          slot_id: ctx.slot.id,
          kind: candidate.kind,
          artifact: candidate.artifact,
          claim: :equivalent,
          proposal: %{
            "resource" => "AshEnterprise.SystemOne.FilterProposal",
            "id" => proposal.id,
            "tenant" => ctx.tenant
          }
        },
        action: :propose,
        authorize?: false
      )

    run =
      Ash.create!(
        ShadowRun,
        %{
          slot_id: ctx.slot.id,
          candidate_id: row.id,
          candidate_hash: candidate.artifact["content_hash"],
          contract_digest: contract_digest,
          mode: :replay
        },
        authorize?: false
      )

    run
    |> Ash.update!(%{complete: true}, action: :complete, authorize?: false)
  end

  defp synthetic_proposal(ctx) do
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
  end

  defp candidate(kind, version, digest, locator) do
    struct(Candidate,
      kind: kind,
      claim: :equivalent,
      artifact: %{
        "type" => "rule_set",
        "key" => "differ.slot",
        "version" => version,
        "content_hash" => digest,
        "locator" => locator
      },
      acceptance: %{"diverge_max" => 0, "min_cases" => 5}
    )
  end
end
