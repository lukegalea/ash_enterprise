# ADR 0101 — Every effects declaration names the outside resources the action needs and the failures it raises

- **Status:** accepted (2026-12-31; drafted proposed 2026-12-29)
- **Date:** 2026-12-29
- **Related:** [ADR 0055](0055-consequential-acts-are-governed-invocations.md) (governed invocation),
  [ADR 0057](0057-actions-declare-their-effects.md) (the effects declaration this extends),
  [ADR 0080](0080-what-if-is-a-scenario-on-the-simulation-twin.md) (execution contexts; the refusal a
  `provide` answers), [ADR 0040](0040-record-dont-recompute.md) (record, don't recompute)

## Context

[ADR 0057](0057-actions-declare-their-effects.md) gave every exposed action one declaration, and
`AshAgent.Effects` carries it. Its option table states consequences: the ACP kind, MCP's four hints, the
approval posture, the intent, the reconcile target, the preconditions. Two facts about an action are absent
from it:

- **Which outside resources the action touches.** `open_world?: true` says the action reaches outside this
  application's own data; it does not say which world — a clock, a random source, an HTTP provider transport,
  a model call, a filesystem outside the data layer, or work enqueued outside the action's transaction. Every
  consumer that wants to substitute the world in a test, or refuse a not-live call before it is made, has to
  know that per action and currently guesses from the kind.
- **Which failures the action may raise.** The platform records outcomes faithfully — provenance gaps are
  recorded as gaps and never read as empty, forecasts abstain in a typed way, attention blocks, and
  [ADR 0055](0055-consequential-acts-are-governed-invocations.md)'s verdicts have an unknown that never
  passes — but all of those are *outcome* records. Nothing is declared *before* the call about what the call
  may raise, so a caller that wants to handle a target's failures has to read its code.

[ADR 0080](0080-what-if-is-a-scenario-on-the-simulation-twin.md) decision 5 already defines what happens
outside `:live`: a BPMN service task or a declared operation call is answered by "a stub the process
declares, or a typed refusal". The stub is declared per call site today. A per-action declaration of the
resources the action needs is the thing that makes one seam serve every call site: a caller provides the
resources the declaration names, and an unmet need refuses instead of reaching the real resource.

The external evidence that this declaration is load-bearing and not ceremony is the Blood language's design
(one function declares the world it touches: `needs`, `fails`, `provide`): Blood's verifier caches verdicts
keyed by the transitive input cone and defines the cache **only for functions that need nothing** — the
declaration is what makes reusing a verdict sound rather than a guess; its `provide` substitutes a declared
stub for a declared need, so a test is deterministic without monkey-patching; and its mutation gate treats a
surviving mutant as a named, decorative guarantee. The same three properties — substitutable, cacheable by
declaration, checkable for decoration — are what the effects declaration unlocks once it carries resources
and failures.

## Decision

**The effects declaration gains two options, `needs` and `fails`, verified at compile time; a scoped
`provide` answers `needs` outside `:live` and refuses what it cannot answer.**

1. **`needs: [atom]`, from the closed set `[:clock, :random, :http, :llm, :fs, :tasks]`.**

   | Need | Meaning |
   |---|---|
   | `:clock` | reads wall-clock or monotonic time |
   | `:random` | draws randomness; a simulation draw must carry [ADR 0080](0080-what-if-is-a-scenario-on-the-simulation-twin.md) decision 9's `random_stream_id` |
   | `:http` | reaches a provider transport (any outbound HTTP) |

2. **`fails: [module]`** — exception modules (each defining `exception/1`) the action may raise; Ash error
   classes qualify. The declaration is exhaustive in intent but verified only for well-formedness: a raise
   outside the declared set is recorded when it happens (the invocation's typed failure), never refused.
3. **Compile diagnostics**, reported the way the declaration's other rules are: a `needs` entry outside the
   closed set is rejected by the option's schema type before any verifier runs; a verifier refuses
   `read_only?: true` with `needs` containing `:tasks` (enqueuing or spawning writes the world, whatever the
   action's type); a `fails` entry whose module does not define `exception/1` is refused by a verifier.
   `:fs` is legal on a `read_only?` action — reading a file does not modify its environment, and refusing
   the honest declaration would leave the world unrecorded exactly where it is most useful (accepted with
   this narrowing, 2026-12-31: the host's file-reading reads declare `:fs`).

4. **Digest stability.** `to_map/1` writes `needs` and `fails` only when non-empty, the way `posture_floor`
   and `edits` are already written only when set, so every approval and digest bound today stays bound.

5. **`provide`.** A provider map keyed by the same closed set, scoped to a process (`AshAgent.Provide.with/2`),
   merged per key over any outer scope, recording beside it the execution context it runs under — `:eval`, or
   `:scenario` by explicit option, never `:live`. A scope never widens liveness: the effective context of an
   invocation is the run's `mode` when there is a run, else the provide scope's context when a scope is
   active, else unstamped (today's behaviour). At the point where a non-live invocation is answered from
   fixtures, a need of the target's declaration with no provider refuses with a typed
   `AshAgent.Provide.NotProvided` (the refusal branch of
   [ADR 0080](0080-what-if-is-a-scenario-on-the-simulation-twin.md) decision 5) and classifies as denied for a
   governed invocation. In `:live`, providers are not consulted — `provide` substitutes the world only where
   the world is already refused. Process dictionaries are not inherited by spawned processes, so a context or
   provider set does not reach an Oban job: a spawned process sees neither, which is the rule
   [ADR 0080](0080-what-if-is-a-scenario-on-the-simulation-twin.md) already states for contexts.

6. **Out of scope here: a verdict cache.** That a check declares no needs and names its inputs would make its
   verdict reusable by `(check_id, inputs_digest)`. The route is declared-only — a heuristic warm re-test was
   tried elsewhere and failed on held-out data. Whether to build it is a separate decision; nothing here
   builds one.

## Does it consume ActorContext?

No. The declaration is compile-time DSL. `provide` is a value read where the effect would happen, like the
execution context is; it adds no grant and no check that queries, and it only ever refuses. Authorization
stays in policies over `ActorContext`.

## Consequences

- An action's world becomes readable where its consequences already are: tool loops, editors, the domain
  map, and every signature surface read `needs` and `fails` beside the hints they already read, and a caller
  can prepare the world (`provide`) or expect its failures without reading code.
- Declaring is per-action work on resources that use the extension; the verifiers make an incomplete
  declaration a compile diagnostic, so the work lands with the code it describes.
- The `provide` seam replaces nothing that exists: ADR 0080's per-call-site stubs keep working, and the
  declaration gives them one keyed source to read instead of a stub per call site, adopted path by path.
- A wrong `needs` declaration is worse than none — it says a not-live run may proceed when it cannot. The
  closed vocabulary and the `read_only?` rule keep the set checkable; they do not make it true. Misses are
  found where refusals happen and where verdicts change.
- The digest device (write only when non-empty) keeps today's approvals bound; the first declaration of
  `needs` or `fails` on an existing action still changes that action's digest, which is correct — its
  identity changed.

## Reversal

Drop the two options and the refusal branch. The declaration returns to consequences-only; the `provide`
seam's callers return to per-call-site stubs; the digests are unchanged, because empty keys are omitted and
removing omitted keys writes the same map. Anything built on the declaration afterwards (signature surfaces,
a declared-only cache, a counterexample gate) loses its source and is reversed with it.
