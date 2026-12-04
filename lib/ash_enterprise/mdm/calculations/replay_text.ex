defmodule AshEnterprise.Mdm.Calculations.ReplayText do
  @moduledoc """
  A match-rule proposal's replay as text for its surface. `part:` picks what:

    * `:summary`: the counts, the split, then each version against the
      stewards on the held-out verdicts and the proposed version's lift, or
      that the held-out evidence is insufficient (S1-108);
    * `:changed_pairs`: one line per pair whose band would move;
    * `:tuning`: one line per rule, its weight before and after.

  Reads only the proposal's own stored replay. A precision, recall or lift with
  no denominator reads "none", never zero. A proposal whose held-out set is
  below the minimum says so and shows no measure at all; one proposed before
  the held-out replay existed says it has no held-out measure.
  """

  use Ash.Resource.Calculation

  @impl true
  def init(opts) do
    if opts[:part] in [:summary, :changed_pairs, :tuning],
      do: {:ok, opts},
      else: {:error, "part must be :summary, :changed_pairs or :tuning"}
  end

  @impl true
  def load(_query, opts, _context) do
    case opts[:part] do
      :summary -> [:replay]
      :changed_pairs -> [:changed_pairs]
      :tuning -> [:tuning]
    end
  end

  @impl true
  def calculate(records, opts, _context) do
    {:ok, Enum.map(records, &text(opts[:part], &1))}
  end

  defp text(:summary, %{replay: %{} = replay}) do
    Enum.join(
      [
        "#{replay["replayed"]} of #{replay["verdicts"]} steward verdicts replayed " <>
          "(#{replay["skipped"]} scored by other rules)",
        "#{replay["changed"]} would change band: #{replay["toward_admit"]} toward admit, " <>
          "#{replay["toward_omit"]} toward omit",
        "#{replay["flips"]} would undo a steward's decision"
        | held_out(replay["split"], replay["held_out"])
      ],
      "\n"
    )
  end

  defp text(:changed_pairs, %{changed_pairs: []}), do: "No pair would change band."

  defp text(:changed_pairs, %{changed_pairs: pairs}) do
    Enum.map_join(pairs, "\n", fn pair ->
      flip = if pair["flip"], do: " (against the steward)", else: ""

      "#{pair["candidate_id"]}: #{pair["verdict"]}, #{pair["before"]} → #{pair["after"]} " <>
        "(#{pair["score_before"]} → #{pair["score_after"]})#{flip}"
    end)
  end

  defp text(:tuning, %{tuning: entries}) do
    Enum.map_join(entries, "\n", fn entry ->
      "#{entry["rule"]}: #{entry["weight_before"]} → #{entry["weight_after"]} (#{entry["status"]})"
    end)
  end

  defp text(_part, _record), do: nil

  defp held_out(_split, nil),
    do: ["No held-out measure: proposed before the held-out replay, so no lift is reported"]

  defp held_out(split, %{"evidence" => "insufficient"} = held_out) do
    [
      split_line(split),
      "Insufficient held-out evidence: #{held_out["replayed"]} held-out verdicts replayed, " <>
        "#{held_out["minimum"]} needed; no precision, recall or lift is reported"
    ]
  end

  defp held_out(split, held_out) do
    [
      split_line(split),
      "Measured on #{held_out["replayed"]} held-out verdicts (minimum #{held_out["minimum"]})",
      version("Active rules", held_out["before"]),
      version("Proposed rules", held_out["after"]),
      "Lift on held-out: precision #{signed(held_out["lift"]["precision"])}, " <>
        "recall #{signed(held_out["lift"]["recall"])}"
    ]
  end

  defp split_line(split) do
    "Learned from #{split["tune"]} tune verdicts; #{split["held_out"]} held out " <>
      "(#{split["tune_percent"]}/#{split["held_out_percent"]} split, seed #{split["seed"]})"
  end

  defp signed(nil), do: "none"
  defp signed("-" <> _ = value), do: value
  defp signed(value), do: "+" <> value

  defp version(label, stats) do
    "#{label}: #{stats["admit"]} admit, #{stats["review"]} review, #{stats["omit"]} omit; " <>
      "agrees with #{stats["agree"]}, disagrees with #{stats["disagree"]}; " <>
      "precision #{stats["precision"] || "none"}, recall #{stats["recall"] || "none"}"
  end
end
