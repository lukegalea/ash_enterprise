defmodule AshInduction.SearchTest do
  use ExUnit.Case, async: true

  alias AshInduction.CandidateResult

  alias AshInduction.TestFixtures.{
    BadShape,
    ChoiceSpace,
    Crasher,
    Crosser,
    JunkMutator,
    Mutator,
    NegativeScorer,
    RigidSpace,
    RootFlips,
    TargetScorer
  }

  @cases [0, 1]
  @opts [max_generations: 5]

  test "solves a two-case compositional target when per-case elitism feeds the parents" do
    {:ok, result} =
      AshInduction.Search.run(
        ChoiceSpace,
        [Crosser, RootFlips],
        TargetScorer,
        @cases,
        @opts ++ [top_k_total: 1, per_case_elitism?: true, early_stop_rounds: 0]
      )

    best = hd(result.candidates)
    assert best.candidate.choices == [:y, :z]
    assert best.total_score == 0.0
    assert result.evaluations > 4
  end

  test "the same target is never solved without per-case elitism" do
    {:ok, result} =
      AshInduction.Search.run(
        ChoiceSpace,
        [Crosser, RootFlips],
        TargetScorer,
        @cases,
        @opts ++ [top_k_total: 1, per_case_elitism?: false, early_stop_rounds: 0]
      )

    # The parent pool keeps only the total and structural champions; the two
    # per-case winners never meet in a crossover, so the solution is out of
    # reach and the best stays at error 1.
    assert hd(result.candidates).total_score == 1.0
    refute Enum.any?(result.candidates, &(&1.candidate.choices == [:y, :z]))
  end

  test "prunes candidates whose complexity no full island can admit" do
    {:ok, result} =
      AshInduction.Search.run(
        ChoiceSpace,
        [JunkMutator],
        TargetScorer,
        @cases,
        @opts ++ [top_k_total: 3, per_case_elitism?: true]
      )

    assert result.pruned > 0
    assert result.evaluations >= 1
    # Junk grows every generation and is pruned, so the winner carries no junk.
    assert hd(result.candidates).complexity_score == 0.0
  end

  test "is deterministic across runs, seeds and concurrency" do
    opts = fn concurrency ->
      @opts ++ [seed: 7, top_k_total: 3, early_stop_rounds: 0, concurrency: concurrency]
    end

    {:ok, first} = AshInduction.Search.run(ChoiceSpace, [Mutator], TargetScorer, @cases, opts.(1))

    {:ok, second} =
      AshInduction.Search.run(ChoiceSpace, [Mutator], TargetScorer, @cases, opts.(1))

    {:ok, other_seed} =
      AshInduction.Search.run(
        ChoiceSpace,
        [Mutator],
        TargetScorer,
        @cases,
        opts.(1) |> Keyword.put(:seed, 99)
      )

    {:ok, concurrent} =
      AshInduction.Search.run(ChoiceSpace, [Mutator], TargetScorer, @cases, opts.(4))

    keys = fn result -> Enum.map(result.candidates, &{&1.key, &1.total_score}) end

    assert keys.(first) == keys.(second)
    assert keys.(first) == keys.(concurrent)
    assert keys.(first) != keys.(other_seed)
    assert first.evaluations == concurrent.evaluations
  end

  test "a crashing proposer is isolated and recorded" do
    {:ok, result} =
      AshInduction.Search.run(
        ChoiceSpace,
        [Crasher, Crosser, RootFlips],
        TargetScorer,
        @cases,
        @opts ++ [early_stop_rounds: 0]
      )

    assert result.crashed == 0
    assert Enum.all?(result.crashed_proposers, &(&1.proposer == :crasher))
    assert length(result.crashed_proposers) == result.generations_run
    assert Enum.all?(result.crashed_proposers, &(&1.reason =~ "boom"))
    # The surviving proposers still drove the search to the solution.
    assert hd(result.candidates).total_score == 0.0
  end

  test "a proposer returning a non-list is recorded as a crash" do
    {:ok, result} =
      AshInduction.Search.run(
        ChoiceSpace,
        [BadShape, RootFlips],
        TargetScorer,
        @cases,
        @opts ++ [early_stop_rounds: 0]
      )

    assert Enum.all?(result.crashed_proposers, &(&1.proposer == :bad_shape))
    assert Enum.all?(result.crashed_proposers, &(&1.reason =~ "non-list"))
    assert length(result.crashed_proposers) == result.generations_run
  end

  test "the evaluation budget stops the search" do
    {:ok, result} =
      AshInduction.Search.run(
        ChoiceSpace,
        [RootFlips],
        TargetScorer,
        @cases,
        @opts ++ [max_evaluations: 3, early_stop_rounds: 0]
      )

    assert result.stop_reason == :budget_exhausted
    assert result.evaluations == 3
  end

  test "candidates that fail validity are refused without evaluation" do
    {:ok, result} =
      AshInduction.Search.run(
        RigidSpace,
        [RootFlips],
        TargetScorer,
        @cases,
        @opts ++ [early_stop_rounds: 0]
      )

    # RootFlips proposes [:y, :x] once; it is refused and marked seen, so the
    # count stops there and its scores are never computed.
    assert result.invalid == 1
    refute Enum.any?(result.candidates, &(&1.key == [:y, :x]))
    # The best survivor is the case-1 champion.
    assert hd(result.candidates).key == [:x, :z]
  end

  test "refuses empty cases and invalid options" do
    assert {:error, :empty_cases} =
             AshInduction.Search.run(ChoiceSpace, [Mutator], TargetScorer, [])

    assert {:error, {:invalid_option, :max_evaluations, -1}} =
             AshInduction.Search.run(ChoiceSpace, [Mutator], TargetScorer, @cases,
               max_evaluations: -1
             )

    assert {:error, {:invalid_option, :concurrency, 0}} =
             AshInduction.Search.run(ChoiceSpace, [Mutator], TargetScorer, @cases, concurrency: 0)
  end

  test "a negative score_case aborts the run" do
    assert {:error, {:negative_score, {:score_case, _key, -1}}} =
             AshInduction.Search.run(ChoiceSpace, [RootFlips], NegativeScorer, @cases)
  end

  test "results come back ranked best-first with a CandidateResult shape" do
    {:ok, result} =
      AshInduction.Search.run(
        ChoiceSpace,
        [RootFlips],
        TargetScorer,
        @cases,
        @opts ++ [early_stop_rounds: 0]
      )

    totals = Enum.map(result.candidates, & &1.total_score)
    assert totals == Enum.sort(totals)
    assert %CandidateResult{} = hd(result.candidates)
    assert result.stop_reason == :generations_exhausted
    assert result.seed == 0
    assert result.generations_run == 5
  end
end
