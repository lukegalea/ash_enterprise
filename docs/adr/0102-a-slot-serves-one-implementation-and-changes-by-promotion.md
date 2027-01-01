# ADR 0102 — A slot serves one implementation and changes by promotion

- **Status:** accepted, built in part (2026-12-31: the ash_promotion package, public, CI green; host adoption in the coding harness open, the business host pending; corrected 2027-01-01: I7, I10 and decision 5 agree with the package, and the limits on rollback and guards are stated)
- **Date:** 2026-12-30
- **Related:** [ADR 0047](0047-learning-produces-proposals.md) (learning produces proposals),
  [ADR 0055](0055-consequential-acts-are-governed-invocations.md) (every consequential act is one governed
  invocation), [ADR 0058](0058-agent-quality-and-releases.md) (a release is a gated, attested manifest),
  [ADR 0077](0077-a-candidate-is-judged-against-recorded-history.md) (a candidate is judged against recorded
  history), [ADR 0079](0079-a-proposal-is-fenced-checked-and-remembered.md) (a proposal is fenced, checked
  and remembered), [ADR 0080](0080-what-if-is-a-scenario-on-the-simulation-twin.md) (every act carries its
  execution context), [ADR 0096](0096-symbolic-induction-produces-proposals.md) (symbolic induction produces
  proposals), [ADR 0100](0100-the-library-offers-exact-versions-and-grants-nothing.md) (the Library offers
  exact versions, and an offer grants nothing)

## Context

Three hosts have written their own draft→validated→active→retired chains, and a fourth exists in
`ash_decisions` and a fifth in `ash_judgments` certification, each with its own actions and none with the
parts that make a swap safe: no pointer naming what currently serves, no shadow traffic, no soft purge, no
rollback. Verified 2026-12-30 against the pinned packages: `AshMdm.Changes.Activate`,
`MappingVersion.Changes.ActivateSuperseding` (with an internal `:demote`),
`ash_compliance`'s `validate/approve/activate_rule_set_revision!`, `ash_decisions` Definition
`draft→published→retired` with `AshDecisions.Replay.compare/4`, and `ash_judgments` certification
`:certified|:revoked`.

The house does have one complete shadow-then-promote convention, bound to projectors:
`AshEvents.Projections.Promotion` (`ash_events_projections`, origin/main `61dc02c`) — `build_shadow!/1`,
`promote/3` with refusal tuples (`{:unexpected_status,..}`, `{:shadow_behind,..}`, `{:shadow_drift,..}`,
`{:differs_from_live,..}`), one transaction under a family advisory lock, symmetric `rollback/2`, and
`serving/2`. It is projector-shaped: it generalises to nothing else, and shadow / cutover / soft-purge /
demote have no product code for any other kind of versioned implementation — not for BEAM modules, not for
device images.

Two platform decisions make a generic slot possible instead of a fifth state machine. [ADR 0079](0079-a-proposal-is-fenced-checked-and-remembered.md)
fixed the proposal axes (`check` `unchecked|passed|failed|errored|incomplete`, disposition
`proposed|approved|rejected|applied|superseded|suppressed`, freshness `current|stale`) and said plainly that
no further proposal state machine is wanted. [ADR 0100](0100-the-library-offers-exact-versions-and-grants-nothing.md)
fixed artifact naming: exact version = type + key + version + content hash, and an offer grants nothing.
[ADR 0080](0080-what-if-is-a-scenario-on-the-simulation-twin.md) already gives every act an execution context
(`:live|:scenario|:eval|:shadow`), and [ADR 0055](0055-consequential-acts-are-governed-invocations.md)
already routes consequential acts through governed invocations with a person's approval. What is missing is
the write side: one named point that serves one implementation and changes only by promotion, for every kind.

## Decision

A **slot** is a named implementation point that serves one current implementation and changes only by
promotion. A slot holds at most three candidates — one `shadow`, one `current`, one `retired` (the retired
candidate stays warm until purged). The package `ash_promotion` owns the slot, its candidate, shadow-run and
seam-journal fragments; hosts instantiate them on their own base resources. The existing convention's
vocabulary is copied verbatim, not reinvented: candidate status is `draft → shadow → active → retired →
released` (plus `withdrawn`), and the refusal atoms follow `AshEvents.Projections.Promotion`'s shape.

Every change moves through the same recorded acts, whatever the kind: **observe** (recorded seam traffic and
readings) → **propose** (a candidate with a linked [ADR 0079](0079-a-proposal-is-fenced-checked-and-remembered.md)-shaped
proposal) → **verify** (the proposal's check recorded against evidence) → **shadow** (a shadow run replaying
recorded traffic, or live shadow beside the current candidate) → **cutover** (`promote`, epoch increments) →
**soft-purge** (`purge`, only at zero in-flight references, never brutal), with symmetric `rollback` while the
retired candidate is unreleased. Kinds differ only in an adapter implementing the `Kind` behaviour (`prepare`,
`evaluate`, `agree?`, `activate`, `references`, `release`, `live_shadow?`).

1. **Position is not disposition.** A candidate's slot position says what is serving; whether a person wants
   it stays on the linked proposal and is read through the `Proposal` behaviour. The package never reads a
   proposal table itself.
2. **Invariants I1–I10**, each a named refusal:
   - **I1** `build_shadow` only from `:draft`, one shadow per slot, only when the linked proposal's check is
     `:passed` → `{:unexpected_status, name, status}`, `{:check_not_passed, check}`.
   - **I2** `promote` only when a shadow run for this exact candidate hash is complete with `gate: :pass` and
     the proposal disposition is approved → `{:no_shadow_run, _}`, `{:gate, :fail | :inconclusive}`,
     `{:not_approved, disposition}`.
   - **I3** evidence is keyed to hashes — candidate artifact hash, contract digest, journal digest, manifest
     digest; any change is stale → `{:stale, :candidate_changed | :contract_changed | :manifest_changed}`.
   - **I4** the swap is one transaction: every row the act touches is written by a conditional update
     (the slot row guarded on the `epoch` it read, each candidate on the status it expects), with the
     expected statuses re-checked in the act; `epoch` increments; a concurrent promote loses →
     `{:unexpected_status, _, _}`. A host may add a per-slot advisory lock for parity with
     `AshEvents.Projections.Promotion`; the package itself needs no repository access to serialize.
   - **I5** `rollback` is the symmetric swap and only while the retired candidate is unreleased →
     `{:retired_released, id}`.
   - **I6** `purge` only a `:retired` candidate and only at zero in-flight references → `{:in_flight, n}`;
     never a brutal purge.
   - **I7** every kind: a second `promote` is refused while a retired candidate is unreleased, because a slot
     holds one retired candidate and it is what a rollback returns to → `{:old_unreleased, id}`. For the BEAM
     kind it is also the runtime's rule: it holds two versions of a module, and a third load kills the old one
     while callers may still hold it.
   - **I8** a shadow evaluation never serves a caller and never applies an effect; its responses go only to
     the seam journal's shadow lane and its diff telemetry.
   - **I9** `unknown` is never coerced: the adapter's `:unknown` routes to the slot's residual route
     (question, human verdict, attention, or none).
   - **I10** only a person — or a governed invocation a person approved, per
     [ADR 0055](0055-consequential-acts-are-governed-invocations.md) — calls `promote`/`rollback`. Machinery
     may propose, verify, shadow and purge. It may put a new candidate in service in no case, and the previous
     one back in service in one case: a guard the person set when promoting is breached (decision 5).
3. **Candidate artifacts are named by [ADR 0100](0100-the-library-offers-exact-versions-and-grants-nothing.md):
   type + key + version + content hash**, plus a decoder-specific locator. Evidence recorded about a
   candidate (shadow runs, checks) is keyed to those hashes; a changed hash is different evidence, never an
   update in place.
4. **Promotion is a person's act or a governed invocation** ([ADR 0047](0047-learning-produces-proposals.md),
   [ADR 0096](0096-symbolic-induction-produces-proposals.md): learners propose; a person activates and is
   author of record; [ADR 0099](0099-a-person-reviews-a-criterion-and-never-their-own-approval.md): the
   approver does not review their own work).
5. **A breached guard demotes; drift reopens a proposal; neither promotes.** A guard is a rule a person may set
   when promoting: the largest share of `unknown` answers allowed over a window of recent requests. It is
   optional, and without one nothing demotes by itself. When it is breached, machinery makes the same swap as a
   rollback (`demote_by_guard`), marked as made by the guard and by no person. That is safe to do without asking
   because it returns to the candidate that served before, which a person had approved. It is possible only while
   that candidate is unreleased; after that the breach is recorded on the reading and nothing is swapped. A guard
   is spent by the swap it makes: it must never return the candidate it just rejected to service. Drift,
   a rising disagreement with the shadow or with human verdicts, writes an `incomplete` check (`reopened:drift`)
   on the linked proposal and swaps nothing. Both must reach a person's attention, which the host wires. What
   proposes next is existing machinery (induction search, a mission, a calibration run) filing a new candidate.
6. **For the BEAM kind the slot enforces the runtime's two-version rule**: at most one unreleased retired
   candidate, soft purge only (`{:error, :in_flight}` while a process holds the module), stateful
   `code_change/3` upgrades are out of scope for the adapter and refused at prepare.

Kinds this decision admits at first: `:rule`, `:model`, `:beam`, `:fpga`, `:projection`; the device contract
and the bitstream kind arrive with the hardware wave and change nothing here.

## Consequences

Easy: a host adopts the lifecycle by instantiating four fragments and wiring three behaviours; every kind
gets shadow, rollback, soft purge and an honest epoch lineage for free; observability can answer "why did
this value count" from the seam journal (request id, epoch, candidate hash) without re-running anything.

Hard: the three duplicate chains above are not migrated by this decision — they keep their actions until a
host adopts a slot for them; two ways to retire a thing (their actions and slot retirement) will coexist.
The pointer lives in the host's tables plus a refreshed cache; readers must accept a just-promoted value may
be a full cache refresh behind on a busy slot.

Limit: a rollback, by a person or by the guard, is possible only until the retired candidate is purged, and the
package sets no minimum time before that. Its purge sweep runs every ten minutes and succeeds once nothing holds
the candidate. For a kind that is never held, such as a rule read from a table, that can be minutes after the
promotion. Until the package has a minimum time, a host must not count on a longer window.

Open in the package at the pinned commit: a guard is not yet spent. It stays on the slot after its swap, and a
second breach returns the rejected candidate to service. Until that is fixed, a host sets no guard.

Foreclosed: auto-promotion on metrics; a fifth proposal state machine; serving shadow evaluations to callers;
brutal purges of BEAM modules; promoting with evidence keyed to a different hash than the candidate.

## Reversal

The slot fragments are additive; a host that stops using them keeps its tables and its audit trail. Unadopt
by: removing the host's fragment instantiations, the three behaviour modules and the surface bindings; the
seam journal tables remain readable history unless the host also drops them (one migration per host). The
package is a dependency pin; removing it is one `mix.exs` line and the pin rows in `docs/BLEEDING-EDGE.md`
if any. Nothing in the platform base changes, so reversal never touches another package.
