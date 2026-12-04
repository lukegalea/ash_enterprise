defmodule AshEnterprise.Mdm.VerdictSplit do
  @moduledoc """
  Splits the pairs stewards decided into a tune set and a held-out set (S1-108,
  ADR 0047 §7: a lift is believed only on held-out data).

  A match-rule proposal (`AshEnterprise.Mdm.MatchRuleProposal`) learns its
  weights from the tune set only and is scored on the held-out set only, so a
  proposal never measures itself on the verdicts it was fitted to.

  The split is deterministic and needs no stored state. A verdict's side is a
  function of its candidate id: the first eight bytes of
  `SHA-256(seed <> ":" <> candidate_id)`, read as an unsigned integer, modulo
  100. Below 30 the pair is held out, otherwise it tunes: a 70/30 split. So
  a pair stays on the same side in every proposal, and a later proposal never
  learns from a pair an earlier one was scored on. Changing the seed or the
  share starts a new split, which is why the proposal records both.

  A held-out set with fewer than 10 replayed verdicts is not evidence: the
  replay reports "insufficient held-out evidence" and no precision, recall or
  lift (`AshEnterprise.Mdm.MatchReplay`).
  """

  # GAP: a deterministic held-out split of labelled pairs beside AshMdm.Tuning
  # (https://github.com/lukegalea/ash_mdm/issues/29). Host-only while this is
  # its only use (ADR 0070 rule of two).

  @seed "ash_enterprise.mdm.verdict_split.v1"
  @held_out_percent 30
  @minimum_held_out 10

  @typedoc "A pair a steward decided, as `AshEnterprise.Mdm.MatchReplay` takes it."
  @type verdict :: %{required(:id) => String.t(), optional(atom()) => term()}

  @doc "The seed the split hashes with."
  @spec seed() :: String.t()
  def seed, do: @seed

  @doc "The share of verdicts held out, in percent."
  @spec held_out_percent() :: pos_integer()
  def held_out_percent, do: @held_out_percent

  @doc "The fewest replayed held-out verdicts that count as evidence."
  @spec minimum_held_out() :: pos_integer()
  def minimum_held_out, do: @minimum_held_out

  @doc "The side of the split a candidate id falls on."
  @spec side(String.t()) :: :tune | :held_out
  def side(id) when is_binary(id) do
    <<bucket::unsigned-64, _rest::binary>> = :crypto.hash(:sha256, @seed <> ":" <> id)
    if rem(bucket, 100) < @held_out_percent, do: :held_out, else: :tune
  end

  @doc "Splits `verdicts` by their ids, keeping their order on each side."
  @spec split([verdict()]) :: %{tune: [verdict()], held_out: [verdict()]}
  def split(verdicts) do
    {held_out, tune} = Enum.split_with(verdicts, &(side(&1.id) == :held_out))
    %{tune: tune, held_out: held_out}
  end

  @doc "The split's parameters, JSON-safe, as a proposal records them."
  @spec describe() :: map()
  def describe do
    %{
      "method" => "sha256(seed:candidate_id), first 8 bytes mod 100 below held_out_percent",
      "seed" => @seed,
      "held_out_percent" => @held_out_percent,
      "tune_percent" => 100 - @held_out_percent,
      "minimum_held_out" => @minimum_held_out
    }
  end
end
