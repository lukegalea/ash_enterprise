# ash_induction

**Deterministic symbolic induction for Ash applications.** Bounded search over a
closed target IR that proposes candidate declarations from recorded evidence,
ranked with an explicit out-of-model share ("none of the above").

The kernel is pure: no database, no processes at rest, no wall-clock timeouts —
search is bounded by seeded `:rand` generation counts and evaluation budgets, so
the same seed and options produce the same result on any machine. There is no
`Code.eval` and no persisted AST anywhere: candidates are data in the target
IR, and the IR's own checker sandbox is the only thing that runs them.

## Scope

* `AshInduction.Search` — execution-guided evolutionary search over a
  caller-declared candidate space. Islands for total score, structural score
  and per-case score bound what is worth executing (branch-and-bound on the
  candidate's complexity, which is a lower bound on every island score).
* `AshInduction.Posterior` — a Boltzmann (softmax) pseudo-posterior over the
  ranked candidates with a synthetic out-of-model program at a constant score.
  `calibrated?` is always `false`: the raw MDL softmax orders candidates, it
  is not a probability until earned on a disjoint held-out split.
* `AshInduction.Bongard` — a three-valued Bongard-style separator search:
  find the conjunction of `:has`/`:neg` probes that puts the in-group in `in`,
  the out-group in `out`, and honestly reports what no fact decides as
  `unknown`. Bitset kernels mirror the short-circuit clause-order semantics of
  an exact-equality three-valued evaluator (strict `===`, absence resolved by
  the schema's `missing` declaration).

`Space`, `Proposer` and `Scorer` are the only extension points: one `Space` per
target IR, with its own validity checker; proposers are bounded and pure;
scorers return non-negative costs where zero is exact.

## What this package is not

It never decides. Persisted proposals, approval and activation belong to the
host application's proposal machinery; the activating person is the author of
record. Probabilities from `AshInduction.Posterior` are advisory ordering
until a host calibrates them on held-out data. Nothing in this package reads a
database, spawns a supervised process, or touches authorization.

## Usage

```elixir
{:ok, result} =
  AshInduction.search(MySpace, [MyMutators], MyScorer, cases,
    seed: 7, max_generations: 10, max_evaluations: 2_000
  )

{:ok, %{separators: separators, posterior: posterior}} =
  AshInduction.Bongard.separate(ingroup, outgroup, triples, schema_map)
```

Run its own suite from this directory (it is a sparse package with no
dependencies):

```
mix test
```
