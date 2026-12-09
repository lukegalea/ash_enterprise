defmodule AshEnterprise.Induction.MatchRuleSearchTest do
  @moduledoc """
  Phase 1 (ADR 0096): structural variants of a match-rule set, measured on
  held-out steward verdicts through `AshMdm.Tuning.Split.measure/2`. The
  fixture plants a noisy rule whose removal lifts held-out precision, and an
  evidence rule whose removal collapses it — the ranking must prefer the
  lift and refuse to rank noise above evidence.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Induction.MatchRuleSearch
  alias AshMdm.Tuning.Split

  # The email carries triple weight, so the base set already admits the clean
  # confirms (score 1.0) — precision and recall are real numbers, and a
  # variant's lift is measurable rather than nil.
  @rules [
    %{"name" => "email_exact", "kind" => "exact", "fields" => ["email"], "weight" => 3.0},
    %{
      "name" => "name_fuzzy",
      "kind" => "fuzzy",
      "field" => "name",
      "algorithm" => "jaro",
      "weight" => 1.0
    }
  ]

  # The seed table's ranges, for a pure test.
  defp band(score) do
    cond do
      Decimal.compare(score, "0.9") != :lt -> {:ok, :admit}
      Decimal.compare(score, "0.5") != :lt -> {:ok, :review}
      true -> {:ok, :omit}
    end
  end

  defp explanation(email, name) do
    %{
      "email_exact" => %{"w" => "1.0", "c" => email},
      "name_fuzzy" => %{"w" => "1.0", "c" => name}
    }
  end

  # 24 comparable verdicts. The email always tells the truth (confirms are
  # "1", rejects "0"); the name is a coin flip — the noise rule.
  # The tune set is big enough for `AshMdm.Tuning`'s ten-labels-per-class
  # floor; the held-out set carries clean confirms so the base's precision
  # and recall are real numbers, not nils.
  defp tune_verdicts do
    for {{verdict, email, name}, i} <-
          Enum.with_index([
            {:match, "1", "1"},
            {:match, "1", "0.5"},
            {:non_match, "0", "1"},
            {:non_match, "0", "0"}
          ]),
        n <- 1..6 do
      %{id: "tune-#{i}-#{n}", verdict: verdict, explanation: explanation(email, name)}
    end
  end

  defp held_out_verdicts do
    for {{verdict, email, name}, i} <-
          Enum.with_index([
            {:match, "1", "1"},
            {:match, "1", "1"},
            {:match, "1", "0.5"},
            {:non_match, "0", "0"},
            {:non_match, "0", "1"}
          ]),
        n <- 1..2 do
      %{id: "held-#{i}-#{n}", verdict: verdict, explanation: explanation(email, name)}
    end
  end

  defp verdicts do
    tune_verdicts() ++ held_out_verdicts()
  end

  describe "search/5" do
    test "ranks dropping the noisy rule above dropping the evidence rule" do
      tune = tune_verdicts()
      held_out = held_out_verdicts()

      assert {:ok, %{variants: variants, stats: stats, advisory?: true}} =
               MatchRuleSearch.search(@rules, tune, held_out, &band/1)

      names = Enum.map(variants, & &1.variant)

      assert {:drop, "name_fuzzy"} in names
      assert {:drop, "email_exact"} in names

      assert Enum.find_index(names, &(&1 == {:drop, "name_fuzzy"})) <
               Enum.find_index(names, &(&1 == {:drop, "email_exact"}))

      # Every variant measured on the same held-out pairs it can account for;
      # the base measures all of them.
      base = Enum.find(variants, &(&1.variant == :base))
      assert base.measured == length(held_out)
      assert stats.variants >= 4
    end

    test "the base variant's lift is zero and the tuned variant appears" do
      assert {:ok, %{variants: variants}} =
               MatchRuleSearch.search(@rules, tune_verdicts(), held_out_verdicts(), &band/1)

      base = Enum.find(variants, &(&1.variant == :base))
      assert base.measure.evidence == :sufficient
      assert Decimal.eq?(base.measure.lift.precision, 0)

      assert Enum.any?(variants, &(&1.variant == :tuned))
      assert Enum.any?(variants, &match?({:tuned_drop, _}, &1.variant))
    end

    test "a variant with insufficient held-out evidence ranks last" do
      verdicts = verdicts()
      %{tune: tune, held_out: held_out} = Split.split(verdicts)

      # The threshold is set so even the base has less evidence than needed.
      assert {:ok, %{variants: variants}} =
               MatchRuleSearch.search(@rules, tune, held_out, &band/1, minimum_held_out: 10_000)

      assert Enum.all?(variants, &(&1.measure.evidence == :insufficient))
      # Deterministic order with all lifts nil: base, then drops by name.
      assert hd(variants).variant == :base
    end

    test "the tuned set keeps the evidence rule" do
      assert {:ok, %{variants: variants}} =
               MatchRuleSearch.search(@rules, tune_verdicts(), held_out_verdicts(), &band/1,
                 tune?: true
               )

      tuned = Enum.find(variants, &(&1.variant == :tuned))

      # With the noise floored at 0.01, the tuned weights keep the evidence
      # rule and weight the noise down; the drop-floored variant exists only
      # when a floored rule is actually present.
      assert Enum.any?(tuned.rules, &(&1["name"] == "email_exact"))
    end

    test "is deterministic" do
      {:ok, first} =
        MatchRuleSearch.search(@rules, tune_verdicts(), held_out_verdicts(), &band/1)

      {:ok, second} =
        MatchRuleSearch.search(@rules, tune_verdicts(), held_out_verdicts(), &band/1)

      assert first == second
    end

    test "refuses an empty base and a non-list held-out" do
      assert {:error, :empty_base_rules} = MatchRuleSearch.search([], [], [], &band/1)

      assert {:error, {:not_a_list, :held_out}} =
               MatchRuleSearch.search(@rules, [], :held_out, &band/1)
    end
  end
end
