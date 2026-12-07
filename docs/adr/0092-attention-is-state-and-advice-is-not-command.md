# ADR 0092 — Attention is state, advice is not command

- **Status:** accepted, not built (2026-12-06)
- **Date:** 2026-12-06
- **Related:** [ADR 0038](0038-models-observe-declarations-decide.md) (models observe, declarations decide),
  [ADR 0039](0039-judgments-are-declared-questions.md) (judgments are declared questions),
  [ADR 0054](0054-mdm-stewardship-is-system-one.md) (MDM stewardship is System One),
  [ADR 0055](0055-consequential-acts-are-governed-invocations.md) (consequential acts are governed invocations)

## Context

Attention today is scattered across `/ui/feedback` kinds, `badge_tones` and `statusBanner`, with no shared model of
what an attention item *is*. OpenBridge's alert concept — alerts as operational state with a lifecycle, not pop-ups
— fits what this host already means elsewhere: an assistant may *ask* for a verdict and the steward confirms
(`effects` with `approval: :confirm`, ADR 0055); unknown is never shown as allowed (ONT-132); blocking conditions
belong in a message bar, never a toast (iX); one element holds high attention per page (Spectrum's attention
hierarchy). OpenBridge's design guideline is Apache-2.0, so the concepts are borrowable now; its code is not
adopted before 2027-05-11 (ADR 0090).

## Decision

- An attention item is a record with a state, never a toast: open, acknowledged, resolved, shelved, blocked, and
  resolved-but-unacknowledged. Lists offer the modes `unacked`, `all`, `shelved`, `blocked`, `rectified`; sort is
  severity, then active before resolved, then unacknowledged first, then newest.
- Severity is `critical | warning | caution`, with one ordered priority list. A counter badge takes the worst open
  severity (PROD-38's queue badge).
- One urgency-animation table for the whole app (fast 400/400, slow 1200/400, very slow 2800/400 ms), synchronized
  to document time; resolved items barely move; caution never flashes.
- Unknown is never shown as allowed: `not_replayed`, `insufficient`, `unreachable` and an unreviewed judgment are
  attention items in the `blocked` state, never a pass (AEG-95, ONT-132).
- Advice is a recommendation beside the current value; it is never a button and never writes (ADR 0038). Setpoint
  is the commanded value. The host already means this: an assistant may *ask* for a verdict (`effects`,
  `approval: :confirm`, ADR 0055) and the steward confirms; a preview or a simulation is advice in the evidence
  column, labelled as simulated (ONT-140, ONT-103).
- Blocking conditions go to a modal or a banner, never a toast (iX). One high-attention element per page (Spectrum).
- Palette choice is the reader's: a day palette, a neutral dark palette, and later an ambient-night palette
  (OpenBridge's day / dusk / night); text roles must measure AA in each palette before it ships.
- The vocabulary maps onto what exists: `badge_tones`, `statusBanner`, `/ui/feedback` kinds. New tokens and a flash
  tempo are not built here.

## Does it consume ActorContext?

No. Attention counts are actor-scoped reads and stay so.

## Consequences

Every surface that shows a problem shows it the same way: a record with a state the reader can act on
(acknowledge, shelve), not a message that vanishes. "Why is this badge red" has one answer — the worst open
severity — instead of per-surface counting rules. The flash tempo becomes a system-wide constant, so a page with
three active alerts does not strobe. The cost: existing feedback call sites migrate from fire-and-forget to
records, surface by surface, when this is built.

## Reversal

The concept layers onto what exists: `/ui/feedback` kinds keep working, and a surface that never adopts attention
records is merely less consistent. Reversal is to stop declaring attention items; nothing in the catalog requires
them, so no host code changes.
