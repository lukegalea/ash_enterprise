defmodule AshEnterprise.Mdm.MatchReplayTest do
  @moduledoc """
  S1-84: a candidate rule set replayed over the pairs stewards decided, beside
  the rules it would replace. S1-108: both versions are measured on the
  held-out verdicts only, and a held-out set below the minimum is insufficient
  evidence with no measure at all. The counts are exact on a fixture whose
  every score can be worked by hand, banded here by the seed table's ranges.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Mdm.MatchReplay
  alias AshMdm.Tuning.Split

  @minimum 10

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

  # The seed table's ranges (`priv/dmn/mdm_match_bands.dmn`), for a pure test.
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

  defp verdicts(spec) do
    for {verdict, email, name, count} <- spec, _ <- 1..count do
      %{id: Ash.UUID.generate(), verdict: verdict, explanation: explanation(email, name)}
    end
  end

  # 12 confirmed: the email always agrees, the name in half. 12 rejected: the
  # email never agrees, the name in 8. Tuning learns that the email is the
  # evidence and floors the name.
  defp tune do
    verdicts([
      {:match, "1", "1", 6},
      {:match, "1", "0.5", 6},
      {:non_match, "0", "1", 8},
      {:non_match, "0", "0", 4}
    ])
  end

  # The same shape, held out: 6 confirmed, 5 rejected.
  defp held_out do
    verdicts([
      {:match, "1", "1", 3},
      {:match, "1", "0.5", 3},
      {:non_match, "0", "1", 3},
      {:non_match, "0", "0", 2}
    ])
  end

  defp proposed(verdicts), do: AshMdm.Tuning.propose(@rules, verdicts).rules

  defp replay(before, after_rules, tune, held_out, band \\ &band/1),
    do: MatchReplay.replay(before, after_rules, %{tune: tune, held_out: held_out}, band, @minimum)

  test "re-scores an explanation the way the matcher folds it" do
    rules = [
      %{"name" => "email_exact", "weight" => 3.0},
      %{"name" => "name_fuzzy", "weight" => 1.0}
    ]

    assert MatchReplay.score(rules, explanation("1", "0.5")) |> Decimal.equal?("0.875")
    # A missing weight counts 1, as in `AshMdm.Match.score/3`.
    assert MatchReplay.score(
             [%{"name" => "email_exact"}, %{"name" => "name_fuzzy"}],
             explanation("1", "0")
           )
           |> Decimal.equal?("0.5")
  end

  test "the counts are exact, and the measure is the held-out set's" do
    tune = tune()
    after_rules = proposed(tune)

    assert Enum.map(after_rules, & &1["weight"]) == [4.6439, 0.01]

    assert {:ok, %{summary: summary, changed: changed}} =
             replay(@rules, after_rules, tune, held_out())

    # What would change: every verdict, on both sides.
    assert Map.take(summary, ~w(verdicts replayed skipped changed toward_admit toward_omit flips)) ==
             %{
               "verdicts" => 35,
               "replayed" => 35,
               "skipped" => 0,
               "changed" => 20,
               "toward_admit" => 9,
               "toward_omit" => 11,
               "flips" => 0
             }

    assert Enum.frequencies_by(changed, &{&1["set"], &1["verdict"], &1["before"], &1["after"]}) ==
             %{
               {"tune", "match", "review", "admit"} => 6,
               {"tune", "non_match", "review", "omit"} => 8,
               {"held_out", "match", "review", "admit"} => 3,
               {"held_out", "non_match", "review", "omit"} => 3
             }

    held = summary["held_out"]

    assert Map.take(held, ~w(verdicts replayed skipped minimum evidence)) == %{
             "verdicts" => 11,
             "replayed" => 11,
             "skipped" => 0,
             "minimum" => 10,
             "evidence" => "sufficient"
           }

    # Active: the half-name confirms (0.75) and the name-only rejects (0.5) wait in review.
    assert held["before"] == %{
             "admit" => 3,
             "review" => 6,
             "omit" => 2,
             "agree" => 5,
             "disagree" => 0,
             "precision" => "1.0000",
             "recall" => "0.5000"
           }

    assert held["after"] == %{
             "admit" => 6,
             "review" => 0,
             "omit" => 5,
             "agree" => 11,
             "disagree" => 0,
             "precision" => "1.0000",
             "recall" => "1.0000"
           }

    assert held["lift"] == %{"precision" => "0.0000", "recall" => "0.5000"}
    refute Map.has_key?(summary, "before")
    refute Map.has_key?(summary, "after")
  end

  test "the rules are never scored on the verdicts they were learned from" do
    tune = tune()
    held_out = held_out()
    after_rules = proposed(tune)

    # Scored with no held-out set, a proposal that fits its tune set perfectly
    # has no measure at all, not a perfect one.
    assert {:ok, %{summary: %{"held_out" => alone}}} = replay(@rules, after_rules, tune, [])

    assert alone == %{
             "verdicts" => 0,
             "replayed" => 0,
             "skipped" => 0,
             "minimum" => 10,
             "evidence" => "insufficient",
             "before" => nil,
             "after" => nil,
             "lift" => nil
           }

    # The measure depends on the held-out set alone: replacing the tune set
    # with pairs the rules get wrong does not move it.
    wrong = verdicts([{:match, "0", "0", 20}, {:non_match, "1", "1", 20}])

    assert {:ok, %{summary: %{"held_out" => with_tune}}} =
             replay(@rules, after_rules, tune, held_out)

    assert {:ok, %{summary: %{"held_out" => with_wrong}}} =
             replay(@rules, after_rules, wrong, held_out)

    assert with_tune == with_wrong
  end

  test "a held-out set below the minimum is insufficient evidence, with no measure" do
    tune = tune()
    # Nine comparable held-out pairs and one scored by other rules: ten verdicts, nine replayed.
    other = %{
      id: Ash.UUID.generate(),
      verdict: :match,
      explanation: %{"rules" => [%{"rule" => "email_exact"}]}
    }

    held_out = [other | verdicts([{:match, "1", "1", 5}, {:non_match, "0", "0", 4}])]

    assert {:ok, %{summary: %{"held_out" => held}, changed: changed}} =
             replay(@rules, proposed(tune), tune, held_out)

    assert held == %{
             "verdicts" => 10,
             "replayed" => 9,
             "skipped" => 1,
             "minimum" => 10,
             "evidence" => "insufficient",
             "before" => nil,
             "after" => nil,
             "lift" => nil
           }

    # What would change is still shown.
    assert length(changed) == 14
  end

  test "an empty verdict history replays nothing and measures nothing" do
    assert {:ok, %{summary: summary, changed: []}} = replay(@rules, @rules, [], [])

    assert Map.take(summary, ~w(verdicts replayed skipped changed flips)) == %{
             "verdicts" => 0,
             "replayed" => 0,
             "skipped" => 0,
             "changed" => 0,
             "flips" => 0
           }

    assert summary["held_out"]["evidence"] == "insufficient"
    assert summary["held_out"]["lift"] == nil
  end

  test "a pair scored by other rules is skipped, never replayed with a guess" do
    other = %{
      id: Ash.UUID.generate(),
      verdict: :match,
      explanation: %{"rules" => [%{"rule" => "email_exact"}]}
    }

    tune = tune()

    assert {:ok, %{summary: summary}} =
             replay(@rules, proposed(tune), [other | tune], held_out())

    assert {summary["verdicts"], summary["replayed"], summary["skipped"]} == {36, 35, 1}
  end

  test "a change that undoes a steward's confirm is a flip, on either side" do
    # Two held-out confirms the email disagrees on: a steward matched them on the name.
    flipped = verdicts([{:match, "0", "1", 2}])
    tune = tune()

    assert {:ok, %{summary: summary, changed: changed}} =
             replay(@rules, proposed(tune), tune, held_out() ++ flipped)

    assert {summary["changed"], summary["flips"]} == {22, 2}

    flips = Enum.filter(changed, & &1["flip"])

    assert flips |> Enum.map(& &1["candidate_id"]) |> Enum.sort() ==
             flipped |> Enum.map(& &1.id) |> Enum.sort()

    assert Enum.all?(
             flips,
             &({&1["set"], &1["before"], &1["after"]} == {"held_out", "review", "omit"})
           )

    # The held-out recall shows it: 6 of 8 confirms admitted, against 3 of 8.
    held = summary["held_out"]
    assert {held["before"]["recall"], held["after"]["recall"]} == {"0.3750", "0.7500"}
    assert held["lift"]["recall"] == "0.3750"
    assert held["after"]["disagree"] == 2
  end

  test "a precision with nothing admitted is none, and so is its lift" do
    held_out = verdicts([{:non_match, "0", "0", 10}])

    assert {:ok, %{summary: %{"held_out" => held}}} = replay(@rules, @rules, [], held_out)

    assert held["evidence"] == "sufficient"
    assert {held["before"]["precision"], held["before"]["recall"]} == {nil, nil}
    assert held["lift"] == %{"precision" => nil, "recall" => nil}
  end

  test "a band table that cannot answer fails the replay" do
    assert {:error, :no_table} =
             replay(@rules, @rules, tune(), held_out(), fn _score -> {:error, :no_table} end)

    # Also when only a held-out pair's score cannot be banded.
    only_zero = fn score ->
      if Decimal.equal?(score, 0), do: {:error, :no_band}, else: band(score)
    end

    assert {:error, :no_band} =
             replay(@rules, @rules, [], verdicts([{:non_match, "0", "0", 1}]), only_zero)
  end

  describe "the verdict split" do
    defp side(id), do: Split.side(id, MatchReplay.split_options())

    test "fixed ids land on the side they had under the host's own split (S1-114)" do
      # Pinned from AshEnterprise.Mdm.VerdictSplit before it moved into ash_mdm:
      # proposals recorded under this seed keep their split.
      held_out = ~w(000000000001 000000000004 000000000005 000000000008 000000000009 000000000012)

      for i <- 1..12 do
        suffix = String.pad_leading(Integer.to_string(i), 12, "0")
        expected = if suffix in held_out, do: :held_out, else: :tune
        assert side("00000000-0000-4000-8000-" <> suffix) == expected, suffix
      end
    end

    test "a verdict's side is the documented hash of its id, every time" do
      ids = for _ <- 1..500, do: Ash.UUID.generate()

      for id <- ids do
        <<bucket::unsigned-64, _::binary>> =
          :crypto.hash(:sha256, "ash_enterprise.mdm.verdict_split.v1:" <> id)

        expected = if rem(bucket, 100) < 30, do: :held_out, else: :tune
        assert side(id) == expected
        assert side(id) == side(id)
      end

      held = Enum.count(ids, &(side(&1) == :held_out))
      # 30% of 500, within a generous margin for a hash.
      assert held in 110..190
    end

    test "split keeps each side's order and loses nothing" do
      verdicts = tune() ++ held_out()
      %{tune: tune, held_out: held_out} = Split.split(verdicts, MatchReplay.split_options())

      assert Enum.all?(tune, &(side(&1.id) == :tune))
      assert Enum.all?(held_out, &(side(&1.id) == :held_out))
      assert Enum.sort_by(tune ++ held_out, & &1.id) == Enum.sort_by(verdicts, & &1.id)
      assert tune == Enum.filter(verdicts, &(&1 in tune))
    end

    test "the recorded split names the seed, the shares and the minimum" do
      assert %{
               "seed" => "ash_enterprise.mdm.verdict_split.v1",
               "held_out_percent" => 30,
               "tune_percent" => 70,
               "minimum_held_out" => 10
             } = Split.describe(MatchReplay.split_options())
    end
  end

  # --- Gate 0: the disjoint held-out replay (ADR 0047 §7) ----------------------

  defp id_verdicts(spec) do
    for {{verdict, email, name}, i} <- Enum.with_index(spec) do
      %{
        id: "verdict-#{i}",
        verdict: verdict,
        explanation: explanation(email, name)
      }
    end
  end

  test "replay_split scores only the held-out split and records both digests" do
    verdicts =
      id_verdicts([{:match, "1", "1"}, {:match, "1", "0.5"}, {:non_match, "0", "1"}])

    {optimise, held_out} = Enum.split(verdicts, 2)
    after_rules = proposed(fixture())

    assert {:ok, %{summary: summary}} =
             MatchReplay.replay_split(@rules, after_rules, optimise, held_out, &band/1)

    assert summary["split_mode"] == "disjoint_held_out"
    assert summary["disjoint"] == true
    assert summary["optimise_count"] == 2
    assert summary["held_out_count"] == 1

    assert summary["optimise_digest"] ==
             AshEnterprise.SystemOne.Splits.split_digest(["verdict-0", "verdict-1"])

    assert summary["held_out_digest"] ==
             AshEnterprise.SystemOne.Splits.split_digest(["verdict-2"])

    # The counts describe the held-out split only.
    assert summary["verdicts"] == 1
    assert summary["replayed"] == 1
  end

  test "replay_split refuses an overlap and an empty held-out split" do
    verdicts = id_verdicts([{:match, "1", "1"}, {:non_match, "0", "0"}])
    after_rules = proposed(fixture())

    assert {:error, {:split_overlap, ["verdict-0", "verdict-1"]}} =
             MatchReplay.replay_split(@rules, after_rules, verdicts, verdicts, &band/1)

    assert {:error, :empty_held_out_split} =
             MatchReplay.replay_split(@rules, after_rules, verdicts, [], &band/1)
  end
end
