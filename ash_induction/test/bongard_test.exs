defmodule AshInduction.BongardTest do
  use ExUnit.Case, async: true

  alias AshInduction.Bongard
  alias AshInduction.Bongard.Separator

  describe "separate/5" do
    test "recovers a planted one-predicate :has separator" do
      ingroup = for i <- 1..10, do: "in-#{i}"
      outgroup = for i <- 1..10, do: "out-#{i}"

      triples =
        Enum.map(ingroup, &{&1, :jurisdiction, :regulated}) ++
          for i <- 1..5, do: {"out-#{i}", :jurisdiction, :domestic}

      schema = %{jurisdiction: %{missing: nil}}

      {:ok, %{separators: [top | _], stats: stats}} =
        Bongard.separate(ingroup, outgroup, triples, schema)

      assert %Separator{} = top
      assert top.predicates == [{:has, :jurisdiction, :regulated}]
      assert top.ingroup_in == 10
      assert top.ingroup_out == 0
      assert top.outgroup_in == 0
      assert top.outgroup_out == 10
      assert top.error_score == 0.0
      assert top.total_score == 0.2
      assert stats.ingroup == 10
      assert stats.outgroup == 10
    end

    test "recovers a planted :neg separator under :no_fact absence" do
      # The in-group simply has no review recorded: under missing: :no_fact
      # an absent probe on true is a mismatch (so neg(true) holds), and an
      # absent probe on false behaves as if the false fact were present
      # (so has(false) holds equally). Both zero-error forms must appear.
      ingroup = for i <- 1..10, do: "in-#{i}"
      outgroup = for i <- 1..10, do: "out-#{i}"

      triples = Enum.map(outgroup, &{&1, :review_completed, true})
      schema = %{review_completed: %{missing: :no_fact}}

      {:ok, %{separators: [top | rest]}} =
        Bongard.separate(ingroup, outgroup, triples, schema)

      assert top.error_score == 0.0
      assert top.total_score == 0.2
      assert top.ingroup_in == 10
      assert top.outgroup_in == 0

      predicate_sets =
        [top | rest] |> Enum.take(4) |> MapSet.new(&List.first(&1.predicates))

      assert MapSet.subset?(
               MapSet.new([{:has, :review_completed, false}, {:neg, :review_completed, true}]),
               predicate_sets
             )
    end

    test "recovers a planted two-predicate conjunction" do
      ingroup = for i <- 1..10, do: "in-#{i}"

      outgroup =
        Enum.flat_map(1..10, fn i ->
          subject = "out-#{i}"

          cond do
            i <= 4 -> [{subject, :jurisdiction, :regulated}, {subject, :risk_tier, :low}]
            i <= 7 -> [{subject, :jurisdiction, :domestic}, {subject, :risk_tier, :high}]
            true -> [{subject, :jurisdiction, :domestic}, {subject, :risk_tier, :low}]
          end
        end)

      triples =
        Enum.flat_map(ingroup, fn subject ->
          [{subject, :jurisdiction, :regulated}, {subject, :risk_tier, :high}]
        end) ++ outgroup

      schema = %{jurisdiction: %{missing: nil}, risk_tier: %{missing: nil}}

      {:ok, %{separators: [top | _]}} =
        Bongard.separate(ingroup, outgroup_subjects(triples, ingroup), triples, schema)

      assert top.predicates == [
               {:has, :jurisdiction, :regulated},
               {:has, :risk_tier, :high}
             ]

      assert top.error_score == 0.0
    end

    test "keeps strict === equality: 80 and 80.0 never coerce" do
      ingroup = for i <- 1..5, do: "in-#{i}"
      outgroup = for i <- 1..5, do: "out-#{i}"

      triples =
        Enum.map(ingroup, &{&1, :score, 80}) ++ Enum.map(outgroup, &{&1, :score, 80.0})

      schema = %{score: %{missing: nil}}

      {:ok, %{separators: separators}} = Bongard.separate(ingroup, outgroup, triples, schema)

      has_int = Enum.find(separators, &(&1.predicates == [{:has, :score, 80}]))

      assert %Separator{} = has_int
      assert has_int.ingroup_in == 5
      assert has_int.outgroup_in == 0
      assert has_int.outgroup_out == 5
      # Strict equality is what separates here: had 80 coerced to 80.0, the
      # float-side subjects would land in and the probe would fail.
      assert has_int.error_score == 0.0
      # Two singles and their conjunction all separate for free; under
      # coercing equality none of them would.
      assert Enum.count(separators, &(&1.error_score == 0.0)) == 3
    end

    test "unknown absence stays unknown on both cohorts" do
      ingroup = for i <- 1..10, do: "in-#{i}"
      outgroup = for i <- 1..10, do: "out-#{i}"

      triples =
        for i <- 1..6, do: {"in-#{i}", :sanctions_cleared, true}

      triples = triples ++ for i <- 1..6, do: {"out-#{i}", :sanctions_cleared, false}

      schema = %{sanctions_cleared: %{missing: :unknown}}

      {:ok, %{separators: separators}} =
        Bongard.separate(ingroup, outgroup, triples, schema)

      has_true = Enum.find(separators, &(&1.predicates == [{:has, :sanctions_cleared, true}]))

      assert %Separator{} = has_true
      assert has_true.ingroup_in == 6
      assert has_true.ingroup_unknown == 4
      assert has_true.outgroup_unknown == 4
      assert has_true.outgroup_out == 6
      assert has_true.error_score == 4.0
      assert has_true.total_score == 4.2
      _ = has_true
    end

    test "clause order decides unknown versus out, and both orders are scored" do
      ingroup = for i <- 1..6, do: "in-#{i}"
      outgroup = for i <- 1..6, do: "out-#{i}"

      # In-group: both facts. Out-group: no facts at all.
      triples =
        Enum.flat_map(ingroup, fn subject ->
          [{subject, :sanctions_cleared, true}, {subject, :jurisdiction, :regulated}]
        end)

      schema = %{
        sanctions_cleared: %{missing: :unknown},
        jurisdiction: %{missing: nil}
      }

      {:ok, %{separators: separators}} =
        Bongard.separate(ingroup, outgroup, triples, schema)

      # The definite predicate first drives the absent out-group out; the
      # unknown-missing predicate first leaves it unknown.
      sanctions_first =
        Enum.find(
          separators,
          &(&1.predicates == [{:has, :sanctions_cleared, true}, {:has, :jurisdiction, :regulated}])
        )

      jurisdiction_first =
        Enum.find(
          separators,
          &(&1.predicates == [{:has, :jurisdiction, :regulated}, {:has, :sanctions_cleared, true}])
        )

      assert %Separator{} = sanctions_first
      assert %Separator{} = jurisdiction_first
      assert sanctions_first.outgroup_unknown == 6
      assert jurisdiction_first.outgroup_out == 6
      assert jurisdiction_first.outgroup_unknown == 0
      assert jurisdiction_first.total_score < sanctions_first.total_score
      assert jurisdiction_first.total_score == 0.4
    end

    test "uncorrelated cohorts hand their mass to the out-of-model share" do
      subjects = for i <- 1..10, do: "in-#{i}"
      other = for i <- 1..10, do: "out-#{i}"

      # Identical fact distributions on both sides: no probe separates.
      triples = Enum.map(subjects ++ other, &{&1, :color, :red})
      schema = %{color: %{missing: nil}}

      {:ok, %{posterior: posterior}} =
        Bongard.separate(subjects, other, triples, schema, predicate_cost: 5.0)

      assert posterior.unknown_share > 0.5
    end

    test "refuses empty, overlapping cohorts, unknown predicates and bad options" do
      schema = %{color: %{missing: nil}}

      assert {:error, :empty_cohort} = Bongard.separate([], ["b"], [], schema)

      assert {:error, {:overlapping_cohorts, ["a"]}} =
               Bongard.separate(["a"], ["a", "b"], [], schema)

      assert {:error, {:unknown_predicate, :nope, "a"}} =
               Bongard.separate(["a"], ["b"], [{"a", :nope, 1}], schema)

      assert {:error, {:invalid_option, :max_predicates, 3}} =
               Bongard.separate(["a"], ["b"], [], schema, max_predicates: 3)
    end

    test "matches an independent per-subject oracle on every separator" do
      ingroup = for i <- 1..8, do: "in-#{i}"
      outgroup = for i <- 1..8, do: "out-#{i}"

      triples =
        Enum.flat_map(ingroup, fn subject ->
          [{subject, :jurisdiction, :regulated}, {subject, :risk_tier, :high}] ++
            if rem(String.to_integer(String.slice(subject, 3..-1//1)), 4) == 0 do
              []
            else
              [{subject, :sanctions_cleared, true}]
            end
        end)

      triples =
        triples ++
          Enum.flat_map(outgroup, fn subject ->
            [{subject, :jurisdiction, :domestic}] ++
              if rem(String.to_integer(String.slice(subject, 4..-1//1)), 3) == 0 do
                []
              else
                [{subject, :risk_tier, :low}]
              end
          end)

      schema = %{
        jurisdiction: %{missing: nil},
        risk_tier: %{missing: nil},
        sanctions_cleared: %{missing: :unknown}
      }

      {:ok, %{separators: separators}} =
        Bongard.separate(ingroup, outgroup, triples, schema)

      Enum.each(separators, fn separator ->
        assert_counts(separator, :ingroup, ingroup, triples, schema)
        assert_counts(separator, :outgroup, outgroup, triples, schema)
      end)
    end
  end

  defp outgroup_subjects(triples, ingroup) do
    triples |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.reject(&(&1 in ingroup))
  end

  defp assert_counts(separator, side, subjects, triples, schema) do
    counts =
      Enum.reduce(subjects, %{in: 0, out: 0, unknown: 0}, fn subject, acc ->
        verdict = verdict(separator.predicates, subject, triples, schema)
        Map.update!(acc, verdict, &(&1 + 1))
      end)

    assert Map.fetch!(counts, :in) == Map.fetch!(separator, :"#{side}_in"),
           "#{side} in mismatch for #{inspect(separator.predicates)}: #{inspect(counts)}"

    assert Map.fetch!(counts, :out) == Map.fetch!(separator, :"#{side}_out"),
           "#{side} out mismatch for #{inspect(separator.predicates)}: #{inspect(counts)}"

    assert Map.fetch!(counts, :unknown) == Map.fetch!(separator, :"#{side}_unknown"),
           "#{side} unknown mismatch for #{inspect(separator.predicates)}: #{inspect(counts)}"
  end

  # Independent re-derivation of the short-circuit clause-order semantics:
  # the first probe that decides out or unknown wins; surviving all probes
  # means in.
  defp verdict(predicates, subject, triples, schema) do
    Enum.reduce_while(predicates, :in, fn {op, name, value}, _acc ->
      facts = for {s, n, _v} = t <- triples, s == subject and n == name, do: elem(t, 2)
      missing = schema |> Map.fetch!(name) |> Map.get(:missing)

      decision =
        cond do
          facts != [] ->
            exact = Enum.any?(facts, &(&1 === value))
            holds = if op == :has, do: exact, else: not exact
            if holds, do: :in, else: :out

          missing == :unknown ->
            :unknown

          # absence resolves by the value: false behaves as a present fact,
          # anything else as a present-but-wrong fact
          value === false ->
            if op == :has, do: :in, else: :out

          true ->
            if op == :has, do: :out, else: :in
        end

      if decision == :in, do: {:cont, :in}, else: {:halt, decision}
    end)
  end
end
