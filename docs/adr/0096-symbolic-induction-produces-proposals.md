# ADR 0096 — Symbolic induction produces proposals

- **Status:** proposed (2026-12-08)
- **Date:** 2026-12-08
- **Related:** [ADR 0035](0035-compliance-is-projected-from-events.md) (`unknown` is never compliant),
  [ADR 0038](0038-models-observe-declarations-decide.md) (models observe; declarations decide; amended with this
  record), [ADR 0041](0041-thresholds-are-dmn-earned-by-calibration.md) (thresholds are DMN, earned by
  calibration),
  [ADR 0043](0043-automation-authority-is-a-grant.md) (automation authority is a grant),
  [ADR 0045](0045-system-one-in-tooling-is-advisory.md) (System One in tooling is advisory),
  [ADR 0047](0047-learning-produces-proposals.md) (learning produces proposals; the activating human is the
  author of record),
  [ADR 0048](0048-a-judgment-is-a-predicate-over-any-set.md) (a judgment is a predicate over any set),
  [ADR 0054](0054-mdm-stewardship-is-system-one.md) (MDM stewardship is System One),
  [ADR 0058](0058-agent-quality-and-releases.md) (agent quality and releases),
  [ADR 0062](0062-planning-proposes-declarations-and-people-commit.md) (planning proposes declarations and people
  commit), [ADR 0070](0070-upstream-first-placement.md) (upstream-first placement),
  [ADR 0076](0076-what-to-ask-is-what-a-requirement-cannot-yet-decide.md) (what to ask is what a requirement cannot
  yet decide), [ADR 0077](0077-a-candidate-is-judged-against-recorded-history.md) (a candidate is judged against
  recorded history), [ADR 0078](0078-values-explain-themselves.md) (a value explains itself),
  [ADR 0079](0079-a-proposal-is-fenced-checked-and-remembered.md) (a proposal is fenced, checked and remembered),
  [ADR 0080](0080-what-if-is-a-scenario-on-the-simulation-twin.md) (what-if is a scenario on the simulation twin),
  [ADR 0082](0082-an-effect-is-an-edit-set.md) (an effect is an edit set)

## Context

A pure-symbolic program-synthesis engine (the AlexNot paper and its repository, reviewed on 2026-12-08 from the
primary source, not the summary) searches a space of programs against recorded examples, ranks the survivors with a
Boltzmann posterior that carries an explicit out-of-model share, and gets most of its lift from bounded, dumb
proposers rather than from its scoring terms. Its engine is small (roughly 65 KB of Python), has no neural
component, and its posterior is explicitly display-only. Roughly half the programs that fit its demonstration set
fail the held-out set.

Verified against this repository on the same day:

- ADR 0047's learner half is partly built: `AshMdm.Tuning` learns Fellegi–Sunter weights, `AshEnterprise.Mdm.MatchReplay`
  replays a candidate rule set over steward verdicts, `AshJudgments.Calibration` proposes band tables — but the
  four-way split discipline those records call for (`optimise` / `calibration` / `test` / `audit`) existed only in
  prose. A search learner that trains and calibrates on the same rows voids any finite-sample claim its calibration
  earned (ADR 0041's bounds are finite-sample).
- ADR 0079 owns the shape every proposal shares; there are already four proposal state machines and no fifth is
  wanted. ADR 0062's planning kernel (`ash_planning`) shows the shape a proposal-producing kernel should take:
  pure, zero-DB, behaviours plus fragments, with the host owning authority.
- `ash_rules`' IR is a closed vocabulary of `:has`/`:neg` triple conjunctions with strict `===` equality and
  three-valued absence semantics, evaluated clause-by-clause with short-circuiting (`AshRules.Evaluator.Set`); the
  vocabulary is data, never quoted code, and nothing on its path runs `Code.eval`. That makes it a safe search
  target: a candidate is data, and the IR's own checker is the sandbox.
- Nothing in this repository or the Elixir ecosystem performs symbolic search, Bongard-style separation, or a
  NOTA posterior. There is no upstream to take it from, and ADR 0070's ladder says a general, product-free
  capability that is missing belongs in its own package.

The inductive leap this record legalizes is narrow: a machine may **propose** candidate declarations inside a
closed IR from recorded evidence, ranked, with an honest share for "none of the above" — never decide, never
activate, never authorize.

## Decision

1. **A pure, zero-DB kernel: `ash_induction`.** A package with no runtime dependencies
   (in-repo sparse at merge; its own repository, lukegalea/ash_induction, since 2026-12-11)
   and no database: `Space` (one per target IR, with its own validity checker), `Proposer` (bounded, pure
   candidate generators), `Scorer` (non-negative costs, zero is exact), `Search` (execution-guided evolutionary
   search bounded by seeded generation counts and evaluation budgets, never wall clocks), `Posterior` (a
   Boltzmann ranking with a synthetic out-of-model entry; `calibrated?` is always `false`), and a three-valued
   Bongard separator (`Bongard`). No Nx and no Bumblebee in the kernel: the hot path is branchy search over terms,
   not dense numerics. No `Code.eval` and no persisted AST anywhere: candidates are data in the target IR, and
   the IR's own checker is the sandbox.

2. **Closed target IRs only.** Induction targets a declared, checkable vocabulary — `AshRules.Ir` predicates,
   `ash_decisions` decision tables, `ash_mdm` mapping operations and match rules, checked `ash_strangler` mapping
   sources, `ash_agent_tools` project laws and gate questions. It never targets arbitrary code.

3. **Persisted proposals conform to ADR 0079.** The kernel produces values; the host files them through its
   existing proposal machinery. The activating person is the author of record (ADR 0028, ADR 0047). Nothing
   auto-adopts in serving; a proposal is fenced, checked and remembered, and its rejection is remembered too.

4. **Gate 0 precedes any search learner: the four-way split discipline in code.** `optimise`, `calibration`,
   `test` and `audit` are disjoint by construction and their disjointness travels with the artifacts. In this
   host, `AshEnterprise.SystemOne.Splits` partitions eval-set documents, refuses an optimise/calibration overlap
   or hash collision, and is enforced at publication (`BandTablePublication`). The MDM proposal path's held-out
   split is carried natively by `ash_mdm` (`AshMdm.Tuning.Split` under `MatchReplay.split_options/0`, landed
   with S1-108/S1-114) — weights are learned on the tune set, the lift is reported on the held-out set, and the
   split's parameters are recorded on the proposal. The calibration half's general shape belongs in
   `ash_judgments` (see the upstream row in `docs/UPSTREAM-EXCEPTIONS.md`); until that lands, the host carries it.

5. **The posterior is advisory until calibrated.** `calibrated?: false` is a property, not a comment: raw MDL
   softmax orders candidates for a person to read. Probabilities enter a decision only through the earned
   calibration path of ADR 0041 — disjoint splits, a person's certification, a published band table — and never
   enter `ash_rules` evaluation or `ActorContext`.

6. **MDM-first vertical sequencing.** Phase 0 is `ash_rules` cohorts over the KYC fact schema (built with this
   record: `AshEnterprise.Induction.RulesSeparator`, with planted-rule recovery and exact evaluator parity in
   `test/ash_enterprise/induction/rules_separator_test.exs`). Phase 1 targets `ash_mdm` mapping operations and
   match rules (with an optional `ash_strangler` mapping source), Phase 2 `ash_decisions` decision tables, Phase
   3 `ash_agent_tools` project laws, Phase 4 a disagreement queue that never biases the random audit sample.
   The full blueprint, gap map and per-phase pass bars live in `docs/plans/ash-induction.md`.

7. **Hard red lines.** No induction on `ActorContext`, row-access grants, or the compliance guard and projector
   paths. No live compliance verdicts from a proposed rule. No replacing the random audit sample (`m = 200`) with
   a disagreement-ranked one. No injecting unasked predicates into an ADR 0076 interview. A what-if evaluation of
   a proposal runs on the scenario twin of ADR 0080, never live.

## Does it consume ActorContext?

The kernel is pure and reads only its arguments: whoever invokes it has already fetched an authorized snapshot of
cohorts and facts through ordinary Ash actions under `ActorContext`, and the snapshot carries no labels of its
own. Writes — filing a proposal, approving, rejecting, activating — are ordinary actions on the host's proposal
resources, governed by the standard grant union, with activation `human_only` per ADR 0043 and ADR 0047. No
policy check queries, and no proposed rule, band or grant reaches a serving path without a person's recorded act.

## Consequences

- The host gains a general propose-from-evidence capability whose every use names its target IR, its splits and
  its human; the ledger question "how is a rule proposed from evidence, and how do you know it generalises?"
  (roadmap `q60`) has a code answer, not a prose one.
- The four-way split is now enforced in code for the System One calibration path, and the MDM proposal path
  earns its lift on a held-out verdict split carried natively by `ash_mdm`; the `ash_judgments` calibration
  extraction is tracked upstream with an exit condition and a removal date.
- The kernel is immediately publishable as a git dependency (zero deps), and its suite runs cold in its own CI and the host's
  `quick` job.
- Proposal review surfaces gain a split line ("disjoint held-out (N optimise / M held-out)") so a reviewer sees
  what a proposal was earned on, and an in-sample proposal still says so honestly.
- Search runs are deterministic in seed and options and identical across concurrency, so a proposal's lineage can
  cite the exact seed that produced it.

## Alternatives considered

- **Nx/Bumblebee in the kernel.** Rejected: no neural component exists in the engine being ported, and the hot
  path is symbolic. A model-driven proposer remains possible later as a `Proposer` implementation behind the same
  behaviour (ADR 0045 territory), outside the kernel.
- **Porting the ARC DSL wholesale.** Rejected: roughly 900 KB of it is ARC-specific; the reusable engine is the
  search, scoring and posterior. Programs become terms in the target IR run by the IR's own evaluator.
- **A fifth proposal state machine in the kernel.** Rejected: ADR 0079 owns proposals; the kernel stays value-only.
- **Building the split discipline straight into `ash_judgments`.** Deferred per ADR 0070's placement: the host
  carries the interim with an upstream row, so a package bump can adopt it without a rewrite here.

## Reversal

Delete `ash_induction/` and the host adapters (`AshEnterprise.Induction.RulesSeparator`,
`AshEnterprise.SystemOne.Splits` wiring), remove the package row and the CI job, and the tree loses the
capability without residue: adopted rules, mappings and band tables are ordinary human-authored artifacts whose
lineage cites a learner — the same shape ADR 0047 already records for `AshMdm.Tuning`. The split discipline is
independent of the kernel and survives its removal; its upstream extraction proceeds on its own row.
