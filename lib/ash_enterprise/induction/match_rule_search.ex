defmodule AshEnterprise.Induction.MatchRuleSearch do
  @moduledoc """
  Phase 1 of the induction programme (ADR 0096): structural variants of a
  tenant's match-rule set, measured on the held-out verdict split — purely
  advisory, purely read-only.

  Given the active rules, the steward verdicts split into tune and held-out
  sets (`AshMdm.Tuning.Split`), and the tenant's banding function, it builds
  a bounded variant family:

    * the base rule set itself (the reference every variant is measured
      against);
    * `drop` one rule at a time (each variant is the set minus one rule);
    * the `tuned` set — what `AshMdm.Tuning.propose/2` learned from the tune
      set, floored rules included;
    * the tuned set with each rule dropped, and the tuned set without its
      floored rules.

  Every variant is measured the same way the proposal path measures:
  `MatchReplay.score/2` bands each held-out verdict under both the base and
  the variant, and `AshMdm.Tuning.Split.measure/2` reports the held-out
  precision and recall and their lift. Variants whose explanations stop
  being comparable under the variant (a dropped rule's pairs) simply measure
  fewer pairs — `:minimum_held_out` guards the evidence, and a variant with
  insufficient evidence ranks last, not first.

  The ranking prefers higher held-out precision lift, then recall lift, then
  the simpler rule set. This module computes; it never writes: a variant
  becomes a proposal only through the existing person-gated path
  (`Mdm.MatchRuleProposal`, ADR 0047, ADR 0079).
  """

  alias AshEnterprise.Mdm.MatchReplay
  alias AshMdm.Tuning
  alias AshMdm.Tuning.Split

  @type rules :: [map()]
  @type verdict :: %{id: String.t(), explanation: map(), verdict: :match | :non_match}
  @type band_fn :: (Decimal.t() -> {:ok, :admit | :review | :omit} | {:error, term()})

  @default_minimum_held_out 10

  @doc """
  Searches the variant family and ranks it by held-out lift.

  `base_rules` is the active rule set's rules; `tune` and `held_out` are the
  steward verdicts already split (`AshMdm.Tuning.Split.split/2`); `band`
  bands a rule-set score the way the tenant's band table does. Options:
  `:minimum_held_out` (default `#{inspect(@default_minimum_held_out)}`) and
  `:tune?` (default `true`; set `false` to skip the tuned variants when the
  caller knows the weights are fresh).

  Returns `{:ok, %{variants: variants, stats: stats, advisory?: true}}` —
  `variants` ranked best-first, each with its `:variant` tag, `:rules`,
  `:measured` pair count and `:measure` (`AshMdm.Tuning.Split.measure/2`'s
  result); or `{:error, term}`.
  """
  @spec search(rules(), [verdict()], [verdict()], band_fn(), keyword()) ::
          {:ok, %{variants: [map()], stats: map(), advisory?: true}} | {:error, term()}
  def search(base_rules, tune, held_out, band, opts \\ [])

  def search([], _tune, _held_out, _band, _opts), do: {:error, :empty_base_rules}

  def search(base_rules, tune, held_out, band, opts)
      when is_list(base_rules) and is_list(tune) and is_list(held_out) do
    minimum = Keyword.get(opts, :minimum_held_out, @default_minimum_held_out)
    tune? = Keyword.get(opts, :tune?, true)

    variants =
      List.wrap({:base, base_rules}) ++
        Enum.flat_map(base_rules, fn rule ->
          [{{:drop, rule["name"]}, base_rules -- [rule]}]
        end)

    variants =
      (variants ++ tuned_variants(base_rules, tune, tune?))
      |> Enum.uniq_by(fn {_, rules} ->
        {length(rules), Enum.map(rules, &{&1["name"], &1["weight"]})}
      end)

    measured =
      for {tag, rules} <- variants do
        outcomes = outcomes(base_rules, rules, held_out, band)

        %{
          variant: tag,
          rules: rules,
          measured: length(outcomes),
          measure: Split.measure(outcomes, minimum_held_out: minimum)
        }
      end

    ranked =
      Enum.sort_by(
        measured,
        &{lift(&1.measure, :precision), lift(&1.measure, :recall), -length(&1.rules),
         variant_order(&1.variant)}
      )

    {:ok,
     %{
       variants: ranked,
       stats: %{
         base_rules: length(base_rules),
         tune: length(tune),
         held_out: length(held_out),
         variants: length(measured),
         minimum_held_out: minimum
       },
       advisory?: true
     }}
  end

  def search(_base, _tune, held_out, _band, _opts) when not is_list(held_out),
    do: {:error, {:not_a_list, :held_out}}

  defp tuned_variants(base_rules, tune, tune?) do
    if tune? and tune != [] do
      %{rules: tuned, report: report} = Tuning.propose(base_rules, tune)
      floored = Enum.map(Enum.filter(report, &(&1["status"] == "floored")), & &1["rule"])

      pairs = [{:tuned, tuned}]

      pairs =
        pairs ++
          Enum.flat_map(tuned, fn rule ->
            [{{:tuned_drop, rule["name"]}, tuned -- [rule]}]
          end)

      if floored == [] do
        pairs
      else
        pairs ++
          [
            {{:tuned_drop_floored, floored}, Enum.reject(tuned, &(&1["name"] in floored))}
          ]
      end
    else
      []
    end
  end

  # Held-out verdicts banded under both versions. Only the base's
  # comparability pre-filters: a variant that drops a rule still scores the
  # pair, with the dropped rule contributing nothing — `MatchReplay.score/2`
  # reads the rules the variant has, not the explanation's other entries.
  defp outcomes(base_rules, variant_rules, held_out, band) do
    for verdict <- held_out,
        MatchReplay.comparable?(base_rules, verdict.explanation),
        {:ok, before_band} <- [band.(MatchReplay.score(base_rules, verdict.explanation))],
        {:ok, after_band} <- [band.(MatchReplay.score(variant_rules, verdict.explanation))] do
      %{id: verdict.id, verdict: verdict.verdict, before: before_band, after: after_band}
    end
  end

  defp lift(measure, _kind) when measure.evidence != :sufficient, do: -1.0
  defp lift(measure, :precision), do: measure.lift.precision || -1.0
  defp lift(measure, :recall), do: measure.lift.recall || -1.0

  # Deterministic final tie-break: base before drops before tuned.
  defp variant_order(:base), do: {0, []}
  defp variant_order({:drop, name}), do: {1, [name]}
  defp variant_order(:tuned), do: {2, []}
  defp variant_order({:tuned_drop, name}), do: {3, [name]}
  defp variant_order({:tuned_drop_floored, names}), do: {4, names}
end
