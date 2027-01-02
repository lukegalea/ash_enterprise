defmodule AshEnterprise.SystemOne.InductionRefutationTest do
  @moduledoc """
  The refutation ledger (ADR 0096 counterexample loop): machinery-written,
  append-only, tenant-scoped, digests only. A recorded refutation comes back as
  a canonical key. That the nightly search then leaves the candidate out is
  `test/ash_enterprise/induction/rederivation_test.exs`.
  """

  use AshEnterprise.DataCase, async: true

  alias AshEnterprise.Induction.Refutations

  @space "laws"
  @predicates [{:has, :jurisdiction, :regulated}]

  setup do
    %{org_a: Ash.UUID.generate(), org_b: Ash.UUID.generate()}
  end

  test "a recorded refutation is append-only and readable by key", %{org_a: org_a} do
    key = Refutations.key_for(@predicates)
    assert String.starts_with?(key, "sha256:")

    row =
      Refutations.record!(@space, @predicates, "out-3",
        tenant: org_a,
        reason: "planted counterexample",
        lineage: %{seed: 0, generation: 1}
      )

    assert row.canonical_key == key
    assert row.refuting_case_ref == "out-3"
    assert row.space == @space

    assert Refutations.keys(@space, org_a) == MapSet.new([key])
  end

  test "the same candidate recorded as predicates or as a key lands on one key", %{org_a: org_a} do
    key = Refutations.key_for(@predicates)

    Refutations.record!(@space, @predicates, "out-1", tenant: org_a)
    Refutations.record!(@space, key, "out-2", tenant: org_a)

    assert Refutations.keys(@space, org_a) == MapSet.new([key])
  end

  test "refutations are tenant-scoped", %{org_a: org_a, org_b: org_b} do
    Refutations.record!(@space, @predicates, "out-1", tenant: org_a)

    assert MapSet.size(Refutations.keys(@space, org_a)) == 1
    assert MapSet.size(Refutations.keys(@space, org_b)) == 0
  end

  test "key_for is deterministic and order-sensitive", _ctx do
    a = [{:has, :jurisdiction, :regulated}, {:has, :risk_tier, :high}]
    b = [{:has, :risk_tier, :high}, {:has, :jurisdiction, :regulated}]

    assert Refutations.key_for(a) == Refutations.key_for(a)
    refute Refutations.key_for(a) == Refutations.key_for(b)
  end
end
