defmodule AshInduction do
  @moduledoc """
  Deterministic symbolic induction: propose candidate declarations inside a
  closed target IR from recorded evidence, and rank them with an explicit
  out-of-model share.

  Three entry points:

    * `search/5` — execution-guided evolutionary search over a caller-declared
      `AshInduction.Space`, driven by `AshInduction.Proposer`s and scored by an
      `AshInduction.Scorer`.
    * `posterior/2` — the Boltzmann pseudo-posterior (`AshInduction.Posterior`)
      over ranked candidates, with a synthetic out-of-model program.
    * `separate/5` — the three-valued Bongard separator search
      (`AshInduction.Bongard`) over `:has`/`:neg` probes.

  The kernel is pure and proposes; it never decides. Nothing here reads a
  database or touches authorization.
  """

  defdelegate search(space, proposers, scorer, cases, opts \\ []),
    to: AshInduction.Search,
    as: :run

  defdelegate posterior(ranked_results, opts \\ []), to: AshInduction.Posterior, as: :compute

  defdelegate separate(ingroup, outgroup, triples, schema, opts \\ []),
    to: AshInduction.Bongard
end
