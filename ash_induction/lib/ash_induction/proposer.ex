defmodule AshInduction.Proposer do
  @moduledoc """
  A bounded, pure candidate proposer ("monkey").

  A proposer receives the current parent candidates, the cases, the context
  and a seeded `:rand` state, and returns new candidates plus the threaded
  state. It must not seed the process-local RNG, read the wall clock, or keep
  state between calls: everything it needs arrives as arguments, and the same
  arguments plus the same rng state must produce the same proposals.

  A proposer that raises does not abort the search: `AshInduction.Search`
  records it in `crashed_proposers` and continues with the survivors.
  """

  alias AshInduction.CandidateResult

  @callback name() :: atom()

  @callback propose(
              parents :: [CandidateResult.t()],
              cases :: [term()],
              context :: term(),
              rng :: :rand.state()
            ) ::
              {[candidate :: term()], :rand.state()}
end
