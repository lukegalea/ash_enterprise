defmodule AshEnterprise.Mdm.MatchReplay do
  @moduledoc """
  Replays a candidate rule set over the pairs stewards already decided, beside
  the rule set it would replace (S1-84), and measures both on held-out verdicts
  only (S1-108). Pure: the bands come from a function the caller passes, so the
  caller decides which band table answers.

  The verdicts arrive split (`AshMdm.Tuning.Split`, under `split_options/0`):
  the tune set the candidate rules were learned from and the held-out set they
  never saw.

  A pair is re-scored from its stored explanation, not from its records: each
  rule's contribution `c` was recorded when the pair was scored, so a new
  weight re-scores it exactly, the way `AshMdm.Match.score/3` folds,
  `sum(w * c) / sum(w)` over every rule. A pair whose explanation does not name
  exactly the rule set's rules was scored by other rules, so it cannot be
  re-scored this way: it is counted as skipped, never replayed with a guess.

  A pair's outcome is its band, `admit`, `review` or `omit`. Against the
  steward's answer, `admit` agrees with a confirm and `omit` with a reject; the
  opposite disagrees, and `review` defers to a person and is neither.

  **What would change** is counted over every replayed verdict, on both sides
  of the split: a pair whose band moves is a change, `toward_admit` or
  `toward_omit` (with `review` between them). A change that lands against the
  steward, a confirmed pair now omitted or a rejected one now admitted, where
  the replaced rules did not, is a flip: the proposal would undo what a person
  decided, whichever side of the split the pair is on. Each change names its
  side (`set`).

  **How well each version agrees with the stewards** is measured on the
  held-out set only (`AshMdm.Tuning.Split.measure/2`), so rules are never
  scored on the verdicts they were learned from. Per version:

    * `precision`: of the held-out pairs it would admit, the share stewards
      confirmed;
    * `recall`: of the held-out pairs stewards confirmed, the share it would
      admit;
    * `lift`: the proposed version's precision and recall minus the active
      one's.

  Either ratio is nil when its denominator is zero, and a lift is nil when
  either side is: no evidence is not a score. With fewer replayed held-out
  verdicts than the minimum, the evidence is `insufficient` and there are no
  per-version measures and no lift at all, only the count.
  """

  @order %{"omit" => 0, "review" => 1, "admit" => 2}
  @bands %{"admit" => :admit, "review" => :review, "omit" => :omit}
  @verdicts %{"match" => :match, "non_match" => :non_match}

  # The split every proposal has recorded since S1-108. The seed is this
  # host's, not ash_mdm's default: a pair keeps the side it had in every
  # earlier proposal, so a later proposal never learns from a pair an earlier
  # one was measured on.
  @split_options [
    seed: "ash_enterprise.mdm.verdict_split.v1",
    held_out_percent: 30,
    minimum_held_out: 10
  ]

  @doc """
  The options of the verdict split (`AshMdm.Tuning.Split`): its seed, the
  share held out (30 percent) and the fewest replayed held-out verdicts that
  count as evidence (10).
  """
  @spec split_options() :: keyword()
  def split_options, do: @split_options

  @typedoc "A pair a steward decided: its candidate id, its explanation and the verdict."
  @type verdict :: %{id: String.t(), explanation: map(), verdict: :match | :non_match}

  @doc "Whether `explanation` names exactly the rules of `rules`."
  @spec comparable?([map()], map()) :: boolean()
  def comparable?(rules, explanation) when is_map(explanation) do
    MapSet.new(rules, & &1["name"]) == MapSet.new(Map.keys(explanation))
  end

  def comparable?(_rules, _explanation), do: false

  @doc "Re-scores a comparable explanation under `rules`' weights."
  @spec score([map()], map()) :: Decimal.t()
  def score(rules, explanation) do
    {total, sum} =
      Enum.reduce(rules, {Decimal.new(0), Decimal.new(0)}, fn rule, {total, sum} ->
        weight = weight(rule)
        contribution = explanation |> Map.fetch!(rule["name"]) |> Map.fetch!("c") |> decimal()
        {Decimal.add(total, weight), Decimal.add(sum, Decimal.mult(weight, contribution))}
      end)

    if Decimal.eq?(total, 0), do: Decimal.new(0), else: Decimal.div(sum, total)
  end

  @typedoc "Verdicts split into the tune set and the held-out set."
  @type split :: %{tune: [verdict()], held_out: [verdict()]}

  @doc """
  Replays the `split` verdicts under `before` and `after`, banding each score
  with `band` (a function from a score to `{:ok, band}` or `{:error, reason}`).
  `minimum_held_out` is the fewest replayed held-out verdicts that count as
  evidence. Returns `{:ok, %{summary: map, changed: [map]}}`, both JSON-safe,
  or the first banding error.
  """
  @spec replay(
          [map()],
          [map()],
          split(),
          (Decimal.t() -> {:ok, atom()} | {:error, term()}),
          pos_integer()
        ) :: {:ok, %{summary: map(), changed: [map()]}} | {:error, term()}
  def replay(before, after_rules, %{tune: tune, held_out: held_out}, band, minimum_held_out) do
    tagged = Enum.map(tune, &{"tune", &1}) ++ Enum.map(held_out, &{"held_out", &1})

    {comparable, skipped} =
      Enum.split_with(tagged, fn {_, v} -> comparable?(before, v.explanation) end)

    with {:ok, pairs} <- outcomes(comparable, before, after_rules, band) do
      changed = pairs |> Enum.reject(&(&1["before"] == &1["after"])) |> Enum.map(&change/1)
      held_out_pairs = Enum.filter(pairs, &(&1["set"] == "held_out"))

      {:ok,
       %{
         summary: %{
           "verdicts" => length(tagged),
           "replayed" => length(pairs),
           "skipped" => length(skipped),
           "changed" => length(changed),
           "toward_admit" => Enum.count(changed, &(&1["direction"] == "toward_admit")),
           "toward_omit" => Enum.count(changed, &(&1["direction"] == "toward_omit")),
           "flips" => Enum.count(changed, & &1["flip"]),
           "held_out" => held_out_measure(held_out, held_out_pairs, minimum_held_out)
         },
         changed: changed
       }}
    end
  end

  # The held-out measure is ash_mdm's; the bands it is given are this host's.
  defp held_out_measure(verdicts, pairs, minimum) do
    measure =
      pairs
      |> Enum.map(&outcome/1)
      |> AshMdm.Tuning.Split.measure(Keyword.put(@split_options, :minimum_held_out, minimum))

    %{
      "verdicts" => length(verdicts),
      "replayed" => measure.measured,
      "skipped" => length(verdicts) - measure.measured,
      "minimum" => measure.minimum,
      "evidence" => Atom.to_string(measure.evidence),
      "before" => json(measure.before),
      "after" => json(measure.after),
      "lift" => json(measure.lift)
    }
  end

  defp outcome(pair) do
    %{
      verdict: Map.fetch!(@verdicts, pair["verdict"]),
      before: Map.fetch!(@bands, pair["before"]),
      after: Map.fetch!(@bands, pair["after"])
    }
  end

  defp json(nil), do: nil

  defp json(map),
    do: Map.new(map, fn {key, value} -> {Atom.to_string(key), json_value(value)} end)

  defp json_value(%Decimal{} = value), do: Decimal.to_string(value, :normal)
  defp json_value(value), do: value

  defp outcomes(verdicts, before, after_rules, band) do
    Enum.reduce_while(verdicts, {:ok, []}, fn {set, verdict}, {:ok, acc} ->
      score_before = score(before, verdict.explanation)
      score_after = score(after_rules, verdict.explanation)

      with {:ok, band_before} <- band.(score_before),
           {:ok, band_after} <- band.(score_after) do
        pair = %{
          "candidate_id" => verdict.id,
          "set" => set,
          "verdict" => to_string(verdict.verdict),
          "before" => to_string(band_before),
          "after" => to_string(band_after),
          "score_before" => rounded(score_before),
          "score_after" => rounded(score_after)
        }

        {:cont, {:ok, [pair | acc]}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, pairs} -> {:ok, Enum.reverse(pairs)}
      error -> error
    end
  end

  defp change(pair) do
    direction =
      if @order[pair["after"]] > @order[pair["before"]], do: "toward_admit", else: "toward_omit"

    flip =
      against?(pair["verdict"], pair["after"]) and not against?(pair["verdict"], pair["before"])

    Map.merge(pair, %{"direction" => direction, "flip" => flip})
  end

  defp against?("match", band), do: band == "omit"
  defp against?("non_match", band), do: band == "admit"

  defp rounded(decimal), do: decimal |> Decimal.round(4) |> Decimal.to_string(:normal)

  # The weight `AshMdm.Match.score/3` uses: a missing or non-positive weight is 1.
  defp weight(%{"weight" => w}) when is_number(w) and w > 0, do: Decimal.from_float(w / 1)
  defp weight(_rule), do: Decimal.new(1)

  # Decimal in memory, a string once the explanation has been through JSON.
  defp decimal(%Decimal{} = value), do: value
  defp decimal(value) when is_binary(value), do: Decimal.new(value)
  defp decimal(value) when is_integer(value), do: Decimal.new(value)
  defp decimal(value) when is_float(value), do: Decimal.from_float(value)
end
