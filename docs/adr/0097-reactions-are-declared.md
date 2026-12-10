# ADR 0097 — Reactions are declared

- **Status:** accepted (2026-12-10)
- **Date:** 2026-12-10
- **Related:** [ADR 0070](0070-upstream-first-placement.md) (upstream-first placement)

## Context
A hook that calls another domain couples the two and teaches the next hook. An Ash signal declares the reaction instead, and each package owns its own rule, so this record only indexes them.

## Decision
Choose the mechanism from these pages. Emit a signal (`emit` in the action) only when another domain reacts and the action needs nothing back.

- Ash [`usage-rules/actions.md`](https://github.com/ash-project/ash/blob/main/usage-rules/actions.md) (emit instead of a hook), [`usage-rules/signals.md`](https://github.com/ash-project/ash/blob/main/usage-rules/signals.md) and the [signals guide](https://hexdocs.pm/ash/signals.html) (signals vs notifiers).
- ash_oban [Signals](https://github.com/lukegalea/ash_oban/blob/main/documentation/topics/signals.md): delivery in Oban jobs, for slow, external or retryable work.
- ash_bpmn [usage rules](https://github.com/lukegalea/ash_bpmn/blob/main/usage-rules.md): `AshBpmn.Changes.StartProcess` and BPMN signal events.
- [ash_events_projections](https://github.com/lukegalea/ash_events_projections/blob/main/usage-rules.md): the replayable record.
- ash_agent [`usage-rules/triggers.md`](https://github.com/lukegalea/ash_agent/blob/main/usage-rules/triggers.md#L10-L14): triggers stay; keep the sweep.

## Consequences
A new cross-domain hook is a review finding. "Signal" means an Ash signal, declared with `emit`; a BPMN signal event is a process element, a different thing.
