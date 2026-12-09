defmodule AshInduction.Search do
  @moduledoc """
  Deterministic execution-guided evolutionary search.

  A pure-Elixir port of the AlexNot search loop (`search_transform.py`),
  replacing its wall-clock limits with deterministic budgets: the same
  `:seed` and options produce the same result on any machine, and results are
  bit-for-bit identical across `concurrency` values (proposer seeds are
  derived per `(seed, generation, proposer)`, and tasks run `ordered: true`).

  The loop evaluates the space's root, then for each generation:

    1. computes island cutoffs from everything evaluated so far — the k-th
       best total score, the k-th best structural score, and the best
       score-per-case (each island score is cost + complexity, so a
       candidate's complexity is a lower bound on every island score);
    2. runs each proposer with a seeded `:rand` state it must thread; a
       proposer that raises or returns a non-list is recorded in
       `crashed_proposers` and skipped;
    3. deduplicates proposals by `Space.canonical_key/1`, shuffles
       deterministically and caps each proposer;
    4. refuses candidates failing `Space.valid?/2`, prunes candidates whose
       complexity exceeds every full island's cutoff (they cannot enter any
       island), executes the rest, and crashes out any candidate whose
       `evaluate/3` returns an error;
    5. selects the next generation's parents as the union of the top-k by
       total score, the top-k by structural score, and the best candidate
       per case (per-case elitism) — over everything evaluated so far, so
       the best candidate never silently drifts out of the parent pool;
    6. stops early when the best total score has not improved for
       `:early_stop_rounds` consecutive generations (`0` disables early
       stopping), or when the evaluation budget is spent. The root is always
       evaluated first, regardless of the budget.
  """

  alias AshInduction.CandidateResult

  @defaults [
    context: %{},
    max_generations: 10,
    early_stop_rounds: 2,
    top_k_total: 3,
    top_k_structural: 2,
    per_case_elitism?: true,
    max_evaluations: 2_000,
    proposer_cap: 200,
    seed: 0,
    concurrency: 1
  ]

  @non_negative [
    :max_generations,
    :early_stop_rounds,
    :top_k_total,
    :top_k_structural,
    :max_evaluations,
    :proposer_cap
  ]

  @doc """
  Runs the search.

  Returns `{:ok, map}` with `:candidates` ranked best-first by total score,
  plus `:evaluations`, `:pruned`, `:invalid`, `:crashed`, `:crashed_proposers`,
  `:generations_run`, `:stop_reason` and `:seed`; or `{:error, term}` for
  empty cases, invalid options, or a scorer/space that returns a negative
  cost.
  """
  @spec run(module(), [module()], module(), [term()], keyword()) ::
          {:ok, map()} | {:error, term()}
  def run(space, proposers, scorer, cases, opts \\ []) do
    opts = Keyword.validate!(opts, @defaults)

    with :ok <- validate_cases(cases),
         :ok <- validate_options(opts) do
      context = Keyword.fetch!(opts, :context)
      state = initial_state(opts)

      case evaluate_root(space, scorer, cases, context, opts, state) do
        {:error, _} = error ->
          error

        {:ok, state} ->
          max_generations = Keyword.fetch!(opts, :max_generations)
          loop(max_generations, space, proposers, scorer, cases, context, opts, state)
      end
    end
  end

  # --- options ------------------------------------------------------------------

  defp validate_cases(cases) do
    if is_list(cases) and cases != [], do: :ok, else: {:error, :empty_cases}
  end

  defp validate_options(opts) do
    bad =
      Enum.find(@non_negative, fn key ->
        value = Keyword.fetch!(opts, key)
        not (is_integer(value) and value >= 0)
      end)

    cond do
      bad != nil ->
        {:error, {:invalid_option, bad, Keyword.fetch!(opts, bad)}}

      Keyword.fetch!(opts, :concurrency) < 1 ->
        {:error, {:invalid_option, :concurrency, Keyword.fetch!(opts, :concurrency)}}

      true ->
        :ok
    end
  end

  # --- state --------------------------------------------------------------------

  defp initial_state(opts) do
    %{
      seed: Keyword.fetch!(opts, :seed),
      max_evaluations: Keyword.fetch!(opts, :max_evaluations),
      evaluated: [],
      seen: MapSet.new(),
      crashed: MapSet.new(),
      crashed_proposers: [],
      evaluations: 0,
      pruned: 0,
      invalid: 0,
      crashed_count: 0,
      best_total: nil,
      no_improvement: 0,
      generations_run: 0
    }
  end

  defp evaluate_root(space, scorer, cases, context, opts, state) do
    candidate = space.root(context)
    key = space.canonical_key(candidate)
    state = %{state | seen: MapSet.put(state.seen, key)}

    empty_cutoffs = %{total: nil, structural: nil, per_case: []}

    case admit(space, scorer, candidate, key, :root, 0, cases, context, empty_cutoffs, opts) do
      {:ok, result} -> {:ok, add_result(state, result)}
      :invalid -> {:ok, %{state | invalid: state.invalid + 1}}
      :pruned -> {:ok, state}
      {:crashed, _reason} -> {:ok, crash_candidate(state, key)}
      {:error, _} = error -> error
    end
  end

  # --- the generational loop ----------------------------------------------------

  defp loop(0, _space, _proposers, _scorer, _cases, _context, _opts, state),
    do: finish(state, :generations_exhausted)

  defp loop(gens_left, space, proposers, scorer, cases, context, opts, state) do
    case run_generation(space, proposers, scorer, cases, context, opts, state) do
      {:ok, state} -> loop(gens_left - 1, space, proposers, scorer, cases, context, opts, state)
      {:early_stop, state} -> finish(state, :early_stop)
      {:budget_exhausted, state} -> finish(state, :budget_exhausted)
      {:error, _} = error -> error
    end
  end

  defp run_generation(space, proposers, scorer, cases, context, opts, state) do
    generation = state.generations_run + 1
    cutoffs = island_cutoffs(state.evaluated, opts, cases)
    parents = parents(state.evaluated, opts, cases)

    {batch, state} =
      propose_batch(space, proposers, parents, cases, context, opts, state, generation)

    case absorb_batch(space, scorer, batch, cases, context, opts, state, generation, cutoffs) do
      {:ok, state} ->
        state = %{state | generations_run: generation}
        state = track_improvement(state)

        if early_stop?(opts, state) do
          {:early_stop, state}
        else
          {:ok, state}
        end

      other ->
        other
    end
  end

  # --- proposing ----------------------------------------------------------------

  defp propose_batch(space, proposers, parents, cases, context, opts, state, generation) do
    concurrency = Keyword.fetch!(opts, :concurrency)
    cap = Keyword.fetch!(opts, :proposer_cap)

    outcomes =
      if concurrency > 1 do
        proposers
        |> Task.async_stream(
          fn mod ->
            {mod, call_proposer(mod, parents, cases, context, state.seed, generation)}
          end,
          max_concurrency: concurrency,
          ordered: true,
          timeout: :infinity
        )
        |> Enum.map(fn {:ok, pair} -> pair end)
      else
        Enum.map(proposers, fn mod ->
          {mod, call_proposer(mod, parents, cases, context, state.seed, generation)}
        end)
      end

    # Dedup, shuffle and cap happen in the caller, in proposer order, so the
    # seen set threads identically whatever the concurrency. Pairs stay
    # {candidate, key} end to end.
    {batches, crashes, state} =
      Enum.reduce(outcomes, {[], [], state}, fn
        {_mod, {:ok, candidates, rng}}, {batches, crashes, state} ->
          {kept, state} = dedup_candidates(space, candidates, state)
          {capped, _rng} = shuffle_cap(kept, rng, cap)
          {batches ++ [capped], crashes, state}

        {mod, {:crash, reason}}, {batches, crashes, state} ->
          crash = %{generation: generation, proposer: mod.name(), reason: reason}
          {batches, crashes ++ [crash], state}
      end)

    state = %{state | crashed_proposers: state.crashed_proposers ++ crashes}
    batch = List.flatten(batches)
    {batch, state}
  end

  defp call_proposer(mod, parents, cases, context, seed, generation) do
    rng = seed_rng(seed, generation, mod)

    try do
      case mod.propose(parents, cases, context, rng) do
        {candidates, rng} when is_list(candidates) -> {:ok, candidates, rng}
        other -> {:crash, "returned a non-list: " <> inspect(other)}
      end
    rescue
      e -> {:crash, Exception.message(e)}
    end
  end

  defp dedup_candidates(space, candidates, state) do
    {pairs, state} =
      Enum.map_reduce(candidates, state, fn candidate, acc ->
        key = space.canonical_key(candidate)

        if MapSet.member?(acc.seen, key) do
          {:skip, acc}
        else
          {{candidate, key}, %{acc | seen: MapSet.put(acc.seen, key)}}
        end
      end)

    {Enum.reject(pairs, &match?(:skip, &1)), state}
  end

  # Deterministic shuffle with the proposer's returned rng state (tags drawn
  # with :rand.uniform_s, stable-sorted), then the per-proposer cap. Operates
  # on {candidate, key} pairs so the key travels with the candidate.
  defp shuffle_cap(pairs, rng, cap) do
    {tagged, _rng} =
      Enum.map_reduce(pairs, rng, fn pair, acc ->
        {draw, acc} = :rand.uniform_s(1_000_000, acc)
        {{pair, draw}, acc}
      end)

    capped =
      tagged
      |> Enum.sort_by(&elem(&1, 1))
      |> Enum.map(&elem(&1, 0))
      |> Enum.take(cap)

    {capped, rng}
  end

  defp seed_rng(seed, generation, mod),
    do:
      :rand.seed_s(
        :exsss,
        {:erlang.phash2({seed, generation, mod}), generation, :erlang.phash2(mod)}
      )

  # --- evaluation ---------------------------------------------------------------

  defp absorb_batch(space, scorer, batch, cases, context, opts, state, generation, cutoffs) do
    Enum.reduce_while(batch, {:ok, state}, fn {candidate, key}, {:ok, state} ->
      if state.evaluations >= state.max_evaluations do
        {:halt, {:budget_exhausted, state}}
      else
        case admit(space, scorer, candidate, key, nil, generation, cases, context, cutoffs, opts) do
          {:ok, result} -> {:cont, {:ok, add_result(state, result)}}
          :invalid -> {:cont, {:ok, %{state | invalid: state.invalid + 1}}}
          :pruned -> {:cont, {:ok, %{state | pruned: state.pruned + 1}}}
          {:crashed, _reason} -> {:cont, {:ok, crash_candidate(state, key)}}
          {:error, _} = error -> {:halt, error}
        end
      end
    end)
  end

  # The gate for one candidate: validity, then the complexity prune, then
  # execution. Returns the CandidateResult, or :invalid / :pruned / {:crashed,
  # reason}, or {:error, _} for a scorer contract violation.
  defp admit(space, scorer, candidate, key, proposer, generation, cases, context, cutoffs, opts) do
    if space.valid?(candidate, context) do
      complexity = space.complexity(candidate, context)

      cond do
        complexity < 0 ->
          {:error, {:negative_score, {:complexity, key, complexity}}}

        pruned?(complexity, cutoffs, opts) ->
          :pruned

        true ->
          finish_admit(
            space,
            scorer,
            candidate,
            key,
            proposer,
            generation,
            cases,
            context,
            complexity
          )
      end
    else
      :invalid
    end
  end

  defp finish_admit(
         space,
         scorer,
         candidate,
         key,
         proposer,
         generation,
         cases,
         context,
         complexity
       ) do
    with {:ok, predictions, pair_scores} <-
           score_all(space, scorer, candidate, cases, context, key),
         {:ok, structural} <-
           structural_score(scorer, candidate, predictions, cases, context, key) do
      error_score = Enum.sum(pair_scores)

      {:ok,
       %CandidateResult{
         candidate: candidate,
         key: key,
         proposer: proposer || :anonymous,
         total_score: error_score + complexity,
         error_score: error_score,
         complexity_score: complexity,
         structural_score: structural + complexity,
         pair_scores: pair_scores,
         predictions: predictions,
         generation: generation
       }}
    end
  end

  defp score_all(space, scorer, candidate, cases, context, key, predictions \\ [], scores \\ [])

  defp score_all(_space, _scorer, _candidate, [], _context, _key, predictions, scores),
    do: {:ok, Enum.reverse(predictions), Enum.reverse(scores)}

  defp score_all(space, scorer, candidate, [case_item | rest], context, key, predictions, scores) do
    case space.evaluate(candidate, case_item, context) do
      {:ok, prediction} ->
        score = scorer.score_case(prediction, case_item, context)

        if score < 0 do
          {:error, {:negative_score, {:score_case, key, score}}}
        else
          score_all(space, scorer, candidate, rest, context, key, [prediction | predictions], [
            score | scores
          ])
        end

      {:error, reason} ->
        {:crashed, reason}
    end
  end

  defp structural_score(scorer, candidate, predictions, cases, context, key) do
    structural =
      if function_exported?(scorer, :structural_distance, 4) do
        scorer.structural_distance(candidate, predictions, cases, context)
      else
        0.0
      end

    if structural < 0 do
      {:error, {:negative_score, {:structural_distance, key, structural}}}
    else
      {:ok, structural}
    end
  end

  defp add_result(state, result) do
    %{
      state
      | evaluated: [result | state.evaluated],
        evaluations: state.evaluations + 1
    }
  end

  defp crash_candidate(state, key) do
    %{
      state
      | crashed: MapSet.put(state.crashed, key),
        crashed_count: state.crashed_count + 1
    }
  end

  # --- islands ------------------------------------------------------------------

  # Cutoffs are the k-th best island score among what is already evaluated;
  # nil (or []) means the island is not full and prunes nothing. A per-case
  # island is always full once anything has been evaluated: every evaluated
  # candidate carries a pair score for every case.
  defp island_cutoffs(evaluated, opts, cases) do
    total = kth_cutoff(evaluated, Keyword.fetch!(opts, :top_k_total), &{&1.total_score, &1.key})

    structural =
      kth_cutoff(
        evaluated,
        Keyword.fetch!(opts, :top_k_structural),
        &{&1.structural_score, &1.key}
      )

    per_case =
      if Keyword.fetch!(opts, :per_case_elitism?) and evaluated != [] do
        for i <- 0..(length(cases) - 1) do
          evaluated |> Enum.min_by(&{case_island_score(&1, i), &1.key}) |> case_island_score(i)
        end
      else
        []
      end

    %{total: total, structural: structural, per_case: per_case}
  end

  defp case_island_score(result, i),
    do: Enum.at(result.pair_scores, i) + result.complexity_score

  defp kth_cutoff([], _k, _sort), do: nil
  defp kth_cutoff(_evaluated, k, _sort) when k <= 0, do: nil

  defp kth_cutoff(evaluated, k, sort) do
    if length(evaluated) >= k do
      evaluated |> Enum.sort_by(sort) |> Enum.at(k - 1) |> then(&elem(sort.(&1), 0))
    else
      nil
    end
  end

  defp pruned?(complexity, cutoffs, opts) do
    total_active = Keyword.fetch!(opts, :top_k_total) > 0 and cutoffs.total != nil
    structural_active = Keyword.fetch!(opts, :top_k_structural) > 0 and cutoffs.structural != nil
    per_case_active = Keyword.fetch!(opts, :per_case_elitism?) and cutoffs.per_case != []

    any_active = total_active or structural_active or per_case_active

    any_active and
      (not total_active or complexity > cutoffs.total) and
      (not structural_active or complexity > cutoffs.structural) and
      (not per_case_active or Enum.all?(cutoffs.per_case, &(complexity > &1)))
  end

  # --- parents and stopping -----------------------------------------------------

  defp parents(evaluated, opts, cases) do
    by_total =
      evaluated
      |> Enum.sort_by(&{&1.total_score, &1.key})
      |> Enum.take(Keyword.fetch!(opts, :top_k_total))

    by_structural =
      evaluated
      |> Enum.sort_by(&{&1.structural_score, &1.key})
      |> Enum.take(Keyword.fetch!(opts, :top_k_structural))

    per_case =
      if Keyword.fetch!(opts, :per_case_elitism?) and evaluated != [] do
        for i <- 0..(length(cases) - 1) do
          Enum.min_by(evaluated, &{case_island_score(&1, i), &1.key})
        end
      else
        []
      end

    Enum.uniq_by(by_total ++ by_structural ++ per_case, & &1.key)
  end

  defp track_improvement(state) do
    best =
      if state.evaluated == [] do
        state.best_total
      else
        state.evaluated |> Enum.map(& &1.total_score) |> Enum.min()
      end

    if state.best_total == nil or (best != nil and best < state.best_total) do
      %{state | best_total: best, no_improvement: 0}
    else
      %{state | no_improvement: state.no_improvement + 1}
    end
  end

  defp early_stop?(opts, state) do
    rounds = Keyword.fetch!(opts, :early_stop_rounds)
    rounds > 0 and state.no_improvement >= rounds
  end

  defp finish(state, reason) do
    candidates = Enum.sort_by(Enum.reverse(state.evaluated), &{&1.total_score, &1.key})

    {:ok,
     %{
       candidates: candidates,
       evaluations: state.evaluations,
       pruned: state.pruned,
       invalid: state.invalid,
       crashed: state.crashed_count,
       crashed_proposers: state.crashed_proposers,
       generations_run: state.generations_run,
       stop_reason: reason,
       seed: state.seed
     }}
  end
end
