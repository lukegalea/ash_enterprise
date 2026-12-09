defmodule AshInduction.Scorer do
  @moduledoc """
  Scores one case: how far a prediction is from what the evidence says.

  `score_case/3` returns a non-negative cost where `0` is exact. A negative
  return is a contract violation: `AshInduction.Search` aborts the whole run
  with `{:error, {:negative_score, _}}` rather than rank nonsense.

  `structural_distance/4` is optional; it defaults to `0.0`. It scores how far
  a candidate's predictions sit from the case structure as a whole — used to
  keep a second island of parents that are interesting for a different reason
  than raw cost.
  """

  @callback score_case(prediction :: term(), case_item :: term(), context :: term()) ::
              number()

  @callback structural_distance(
              candidate :: term(),
              predictions :: [term()],
              cases :: [term()],
              context :: term()
            ) ::
              number()

  @optional_callbacks [structural_distance: 4]
end
