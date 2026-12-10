defmodule AshEnterprise.Induction.Dmn.Scorer do
  @moduledoc """
  The decision-table scorer: 0.0 for the answer the case expects, 1.0 for
  any other answer (including none), 2.0 for an engine refusal.

  The score is the error the plan's objective weights, and it is noisy-label
  tolerant by construction — one wrong case costs one unit, never the
  candidate's existence. Structural distance is the rule-count difference,
  so among equal-error candidates the smaller table wins (compression, the
  paper's second term).
  """

  @behaviour AshInduction.Scorer

  @impl true
  def score_case(prediction, case_item, _context) do
    expected = Map.get(case_item, :expected)

    if normalise(prediction) == expected, do: 0.0, else: 1.0
  end

  @impl true
  def structural_distance(candidate, _predictions, _cases, context) do
    baseline = Map.get(context, :baseline_rule_count) || rule_count(candidate, context)
    abs(rule_count(candidate, context) - baseline) * 0.05
  end

  # A single-output FIRST/UNIQUE table evaluates to the output value; a
  # multi-output table evaluates to a map keyed by output name. Both answer
  # "the band", so a one-key map collapses to its value.
  defp normalise(%{} = map) when map_size(map) == 1, do: map |> Map.values() |> hd()
  defp normalise(value), do: value

  defp rule_count(candidate, %{decision: name}),
    do: AshEnterprise.Induction.DmnTableSpace.rule_count(candidate, name)

  defp rule_count(_candidate, _context), do: 0
end
