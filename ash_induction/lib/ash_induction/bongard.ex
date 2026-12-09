defmodule AshInduction.Bongard do
  @moduledoc """
  A three-valued Bongard-style separator search over `:has`/`:neg` probes.

  Given an in-group, an out-group and working-memory triples, it searches the
  conjunctions of up to `:max_predicates` probes that put the in-group's
  members in `in` and the out-group's members in `out` — and reports what no
  fact decides as `unknown`, never folding it into either side.

  ## Semantics

  The bitset kernels mirror, exactly, a strict-equality three-valued set
  evaluator over designated subjects:

    * values match with `===` — no numeric coercion (`80` and `80.0`
      differ);
    * absence of a fact resolves by the schema's `missing` declaration:
      `:unknown` lands in `unknown`; `false`/`:no_fact` resolves an absent
      probe on `false` as a *present* fact, and anything else as a mismatch
      (present but wrong);
    * a conjunction short-circuits in clause order: the first probe that
      decides a subject settles it, so with unknowns present the clause
      *order* changes how many subjects land in `out` versus `unknown` —
      both orders are evaluated and scored whenever that can differ.

  ## Scores

  `error_score = fn_weight * in-group subjects in out + fp_weight * out-group
  subjects in in + unknown_weight * unknown subjects on both sides`;
  `complexity_score = predicate_cost * predicate count`; the two sum to
  `total_score`. Ranked candidates feed an `AshInduction.Posterior` whose
  dummy score defaults to the chance-level baseline — half the in-group
  times `fn_weight` plus half the out-group times `fp_weight` — so cohorts
  no probe separates hand their mass to the out-of-model share.

  This module is pure data-in, data-out over a plain schema map; the host
  adapter compiles its separators into the target IR and validates them with
  the IR's own checker.
  """

  import Bitwise

  alias AshInduction.Posterior

  defmodule Separator do
    @moduledoc """
    One candidate separator: an ordered conjunction of probes and the
    three-valued counts it produced on both cohorts.

    `predicates` is a list of `{op, predicate_name, value}` tuples in clause
    order; clause order is meaningful when any probe can land in `unknown`.
    """

    defstruct [
      :predicates,
      :ingroup_in,
      :ingroup_out,
      :ingroup_unknown,
      :outgroup_in,
      :outgroup_out,
      :outgroup_unknown,
      :error_score,
      :complexity_score,
      :total_score,
      :weights
    ]

    @type predicate() :: {:has | :neg, atom(), term()}

    @type t() :: %__MODULE__{
            predicates: [predicate()],
            ingroup_in: non_neg_integer(),
            ingroup_out: non_neg_integer(),
            ingroup_unknown: non_neg_integer(),
            outgroup_in: non_neg_integer(),
            outgroup_out: non_neg_integer(),
            outgroup_unknown: non_neg_integer(),
            error_score: float(),
            complexity_score: float(),
            total_score: float(),
            weights: map()
          }
  end

  @defaults [
    max_predicates: 2,
    top_k: 20,
    fn_weight: 1.0,
    fp_weight: 1.0,
    unknown_weight: 0.5,
    predicate_cost: 0.2,
    temperature: 1.0,
    dummy_score: nil
  ]

  @doc """
  Searches for separators between the cohorts.

  `ingroup` and `outgroup` are non-empty collections of subject terms; their
  overlap is refused. `triples` are `{subject, predicate, value}` tuples over
  those subjects (triples about other subjects are ignored). `schema` maps
  each predicate atom to a map carrying `:missing` (`false`, `:unknown` or
  `:no_fact`, matching the target evaluator's absence semantics).

  Returns `{:ok, %{separators: [Separator.t()], posterior: Posterior.t(),
  stats: map()}}` or `{:error, term}`.
  """
  @spec separate(Enumerable.t(), Enumerable.t(), [tuple()], map(), keyword()) ::
          {:ok, %{separators: [Separator.t()], posterior: Posterior.t(), stats: map()}}
          | {:error, term()}
  def separate(ingroup, outgroup, triples, schema, opts \\ []) do
    opts = Keyword.validate!(opts, @defaults)
    ingroup = cohort(ingroup)
    outgroup = cohort(outgroup)
    schema = canonical_schema(schema)

    with :ok <- validate_cohorts(ingroup, outgroup),
         :ok <- validate_schema(schema),
         :ok <- validate_triples(triples, schema),
         :ok <- validate_opts(opts) do
      universe = Enum.uniq(ingroup ++ outgroup) |> Enum.sort()
      index = Map.new(Enum.with_index(universe), fn {subject, i} -> {subject, i} end)
      ingroup_mask = mask_for(ingroup, index)
      outgroup_mask = mask_for(outgroup, index)

      by_pred = triples_by_predicate(triples, index)
      probes = atomic_probes(by_pred, schema, universe)

      probe_masks =
        Map.new(probes, &{&1, single_probe_masks(&1, by_pred, schema, index, length(universe))})

      candidates =
        case Keyword.fetch!(opts, :max_predicates) do
          1 -> Enum.map(probes, &[&1])
          2 -> Enum.map(probes, &[&1]) ++ conjunctions(probes, probe_masks)
        end

      weights = %{
        fn_weight: Keyword.fetch!(opts, :fn_weight),
        fp_weight: Keyword.fetch!(opts, :fp_weight),
        unknown_weight: Keyword.fetch!(opts, :unknown_weight),
        predicate_cost: Keyword.fetch!(opts, :predicate_cost)
      }

      separators =
        candidates
        |> Enum.map(&build_separator(&1, probe_masks, ingroup_mask, outgroup_mask, weights))
        |> Enum.sort_by(
          &{&1.total_score, length(&1.predicates), &1.ingroup_unknown + &1.outgroup_unknown,
           &1.predicates}
        )
        |> Enum.take(Keyword.fetch!(opts, :top_k))

      dummy_score =
        Keyword.fetch!(opts, :dummy_score) ||
          0.5 * (length(ingroup) * weights.fn_weight + length(outgroup) * weights.fp_weight)

      posterior =
        Posterior.compute(
          Enum.map(separators, &%{candidate: &1, key: &1.predicates, score: &1.total_score}),
          top_k: Keyword.fetch!(opts, :top_k),
          temperature: Keyword.fetch!(opts, :temperature),
          dummy_score: dummy_score
        )

      {:ok,
       %{
         separators: separators,
         posterior: posterior,
         stats: %{
           probes: length(probes),
           candidates: length(candidates),
           ingroup: length(ingroup),
           outgroup: length(outgroup),
           universe: length(universe)
         }
       }}
    end
  end

  # --- inputs -------------------------------------------------------------------

  defp cohort(subjects) when is_list(subjects), do: Enum.uniq(subjects)
  defp cohort(%MapSet{} = subjects), do: MapSet.to_list(subjects) |> Enum.uniq()
  defp cohort(other) when is_struct(other), do: Enum.to_list(other) |> Enum.uniq()
  defp cohort(other), do: Enum.to_list(other) |> Enum.uniq()

  defp mask_for(subjects, index) do
    Enum.reduce(subjects, 0, fn subject, mask -> mask ||| 1 <<< Map.fetch!(index, subject) end)
  end

  defp validate_cohorts([], _outgroup), do: {:error, :empty_cohort}
  defp validate_cohorts(_ingroup, []), do: {:error, :empty_cohort}

  defp validate_cohorts(ingroup, outgroup) do
    overlap =
      MapSet.new(ingroup)
      |> MapSet.intersection(MapSet.new(outgroup))
      |> MapSet.to_list()
      |> Enum.sort()

    if overlap == [] do
      :ok
    else
      {:error, {:overlapping_cohorts, overlap}}
    end
  end

  defp validate_schema(schema) when is_map(schema), do: :ok
  defp validate_schema(other), do: {:error, {:invalid_schema, other}}

  defp validate_triples(triples, schema) do
    Enum.find_value(triples, :ok, fn
      {subject, name, _value} when is_atom(name) or is_binary(name) ->
        if Map.has_key?(schema, name_key(name)) do
          nil
        else
          {:error, {:unknown_predicate, name, subject}}
        end

      other ->
        {:error, {:invalid_triple, other}}
    end)
  end

  # Predicate names canonicalize to strings for every lookup: the kernel
  # accepts either form from its caller and stores the caller's own form in
  # the separator, so nothing here makes an atom from a string.
  defp name_key(name) when is_atom(name), do: Atom.to_string(name)
  defp name_key(name) when is_binary(name), do: name
  defp name_key(name), do: name

  defp canonical_schema(schema), do: Map.new(schema, fn {k, v} -> {name_key(k), v} end)

  defp validate_opts(opts) do
    max_predicates = Keyword.fetch!(opts, :max_predicates)

    if max_predicates in [1, 2] do
      :ok
    else
      {:error, {:invalid_option, :max_predicates, max_predicates}}
    end
  end

  # --- probes -------------------------------------------------------------------

  defp triples_by_predicate(triples, index) do
    Enum.reduce(triples, %{}, fn {subject, name, value}, acc ->
      if Map.has_key?(index, subject) do
        Map.update(acc, name, %{subject => [value]}, fn per_subject ->
          Map.update(per_subject, subject, [value], &[value | &1])
        end)
      else
        acc
      end
    end)
  end

  defp by_pred_entry(by_pred, name) do
    Enum.find_value(by_pred, %{}, fn {key, per_subject} ->
      if name_key(key) == name_key(name), do: per_subject, else: nil
    end)
  end

  defp caller_name(by_pred, name) do
    Enum.find_value(by_pred, name, fn {key, _} ->
      if name_key(key) == name_key(name), do: key, else: nil
    end)
  end

  # Atomic probes: every observed value of every predicate over the universe,
  # in both ops; plus a synthesized `false` probe for predicates whose absence
  # resolves as false (`missing: false` / `:no_fact`) when any subject lacks
  # the predicate. Deterministic: predicates and values in term order.
  defp atomic_probes(by_pred, schema, universe) do
    observed =
      by_pred
      |> Enum.sort()
      |> Enum.flat_map(fn {name, per_subject} ->
        values =
          per_subject
          |> Map.values()
          |> List.flatten()
          |> Enum.uniq()
          |> Enum.sort()

        for value <- values, op <- [:has, :neg], do: {op, name, value}
      end)

    synthesized =
      schema
      |> Enum.sort()
      |> Enum.flat_map(fn {name, fact} ->
        missing = Map.get(fact || %{}, :missing)

        lacks =
          Enum.any?(universe, fn subject ->
            not Map.has_key?(by_pred_entry(by_pred, name), subject)
          end)

        if lacks and missing in [false, :no_fact] do
          # The caller's own name form, so the stored probe matches.
          name = caller_name(by_pred, name)
          for op <- [:has, :neg], do: {op, name, false}
        else
          []
        end
      end)

    Enum.uniq(observed ++ synthesized)
  end

  # One probe's three masks over the universe, mirroring the target
  # evaluator's designated-set probe: exact matches, present-but-different,
  # and absence resolved by the schema's missing declaration.
  defp single_probe_masks({op, name, value}, by_pred, schema, index, universe_count) do
    per_subject = by_pred_entry(by_pred, name)

    {exact, any} =
      Enum.reduce(per_subject, {0, 0}, fn {subject, values}, {exact, any} ->
        i = 1 <<< Map.fetch!(index, subject)

        exact =
          if Enum.any?(values, &(&1 === value)) do
            exact ||| i
          else
            exact
          end

        {exact, any ||| i}
      end)

    universe_mask = (1 <<< universe_count) - 1
    absent = universe_mask &&& bnot(any)
    mismatch = any &&& bnot(exact)

    {present_absent, mismatch_absent, unknown_absent} =
      case split_absent(Map.get(Map.fetch!(schema, name_key(name)) || %{}, :missing), value) do
        :present -> {absent, 0, 0}
        :mismatch -> {0, absent, 0}
        :unknown -> {0, 0, absent}
      end

    case op do
      :has -> {exact ||| present_absent, mismatch ||| mismatch_absent, unknown_absent}
      :neg -> {mismatch ||| mismatch_absent, exact ||| present_absent, unknown_absent}
    end
  end

  # Absence resolution, matching the target evaluator: `missing: :unknown`
  # → unknown; otherwise an absent probe on `false` behaves as if the
  # synthesized false fact were present; anything else is a mismatch.
  defp split_absent(:unknown, _value), do: :unknown
  defp split_absent(_missing, value) when value === false, do: :present
  defp split_absent(_missing, _value), do: :mismatch

  # Ordered conjunctions. The two-probe short-circuit in clause order:
  #   in = p1.in & p2.in
  #   out = p1.out | (p1.in & p2.out)
  #   unknown = p1.unknown | (p1.in & p2.unknown)
  # Probe sets partition the universe, so this is exact. With unknowns on
  # either side, clause order moves subjects between `out` and `unknown`,
  # so both orders are evaluated; without unknowns the orders are identical.
  # Same predicate and value with opposite ops contradict and are skipped.
  defp conjunctions(probes, probe_masks) do
    indices = 0..(length(probes) - 1)//1

    for {p1, i} <- Enum.with_index(probes),
        j <- indices,
        j > i,
        p2 = Enum.at(probes, j),
        not contradicting?(p1, p2),
        order <- orders(p1, p2, probe_masks) do
      order
    end
  end

  defp orders(p1, p2, probe_masks) do
    {_, _, u1} = Map.fetch!(probe_masks, p1)
    {_, _, u2} = Map.fetch!(probe_masks, p2)

    if u1 == 0 and u2 == 0 do
      [[p1, p2]]
    else
      [[p1, p2], [p2, p1]]
    end
  end

  defp contradicting?({op1, name, value}, {op2, name, value}), do: op1 != op2

  defp contradicting?({op1, n1, value}, {op2, n2, value}),
    do: op1 != op2 and name_key(n1) == name_key(n2)

  defp contradicting?(_, _), do: false

  # --- separators ---------------------------------------------------------------

  defp build_separator(predicates, probe_masks, ingroup_mask, outgroup_mask, weights) do
    {in_mask, out_mask, unknown_mask} =
      case predicates do
        [p] ->
          Map.fetch!(probe_masks, p)

        [p1, p2] ->
          {i1, o1, u1} = Map.fetch!(probe_masks, p1)
          {i2, o2, u2} = Map.fetch!(probe_masks, p2)

          {
            i1 &&& i2,
            o1 ||| (i1 &&& o2),
            u1 ||| (i1 &&& u2)
          }
      end

    counts = fn mask ->
      {popcount(mask &&& ingroup_mask), popcount(mask &&& outgroup_mask)}
    end

    {i_in, o_in} = counts.(in_mask)
    {i_out, o_out} = counts.(out_mask)
    {i_unknown, o_unknown} = counts.(unknown_mask)

    error =
      i_out * weights.fn_weight + o_in * weights.fp_weight +
        weights.unknown_weight * (i_unknown + o_unknown)

    complexity = length(predicates) * weights.predicate_cost

    %Separator{
      predicates: predicates,
      ingroup_in: i_in,
      ingroup_out: i_out,
      ingroup_unknown: i_unknown,
      outgroup_in: o_in,
      outgroup_out: o_out,
      outgroup_unknown: o_unknown,
      error_score: error * 1.0,
      complexity_score: complexity * 1.0,
      total_score: (error + complexity) * 1.0,
      weights: weights
    }
  end

  # Brian Kernighan's bit count: clears the lowest set bit each step, so the
  # loop runs once per set bit. Pure Elixir, no NIFs, bignum-safe.
  defp popcount(0), do: 0
  defp popcount(mask) when is_integer(mask) and mask > 0, do: popcount(mask, 0)

  defp popcount(0, acc), do: acc
  defp popcount(mask, acc), do: popcount(mask &&& mask - 1, acc + 1)
end
