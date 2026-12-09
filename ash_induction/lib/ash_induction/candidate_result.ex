defmodule AshInduction.CandidateResult do
  @moduledoc """
  One evaluated candidate: the candidate, where it came from, and its scores.

  `total_score` is the search's primary cost (`error_score + complexity_score`);
  `structural_score` is the optional second island's cost
  (`structural_distance + complexity_score`). `pair_scores` holds one
  `score_case` value per case, in case order; `predictions` holds one
  prediction per case, in case order.
  """

  @enforce_keys [
    :candidate,
    :key,
    :proposer,
    :total_score,
    :error_score,
    :complexity_score,
    :structural_score,
    :pair_scores,
    :predictions,
    :generation
  ]

  defstruct [
    :candidate,
    :key,
    :proposer,
    :total_score,
    :error_score,
    :complexity_score,
    :structural_score,
    :pair_scores,
    :predictions,
    :generation
  ]

  @type t() :: %__MODULE__{
          candidate: term(),
          key: term(),
          proposer: atom(),
          total_score: number(),
          error_score: number(),
          complexity_score: number(),
          structural_score: number(),
          pair_scores: [number()],
          predictions: [term()],
          generation: non_neg_integer()
        }
end
