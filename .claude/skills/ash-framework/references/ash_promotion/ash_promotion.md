# Rules for working with AshPromotion

- Instantiate all four fragments (`AshPromotion.Slot`, `AshPromotion.Candidate`, `AshPromotion.ShadowRun`,
  `AshPromotion.SeamRow`) on host base resources, and list the four modules in `config :ash_promotion`.
  The fragments declare no tenancy, policies or data layer — those are the host's, as with every `ash_*`
  fragment.
- Position is not disposition: the slot's pointers say what serves; whether a person wants a candidate is
  on the linked proposal. The package reads proposals only through the `AshPromotion.Proposal` behaviour —
  never add a proposal table here, and never read one from here.
- `promote` and `rollback` are a person's act (or a governed invocation a person approved): declare
  `human_only` / approval-confirm effect posture on those actions in the host. Machinery owns `propose`,
  `verify`, `build_shadow`, `purge`, `record_reading`, `demote_by_guard`.
- The loop that reopens ships on the Slot fragment: three `ash_oban` scheduled sweeps (reading `*/5`,
  purge and trim `*/10`, queue `ash_promotion_sweeps`). The crons are hardcoded DSL defaults — the DSL
  cannot read application config; declare your own trigger with a distinct name over the same
  `sweep_*` action to add a cadence (a same-name re-declaration does not override the fragment's).
  Purge refusals are telemetry inside the sweep, never errors; the reading sweep's guard demote and
  `AshPromotion.Reopen.record_drift/2` are machinery — they never promote.
- The Slot fragment gained `drift_max` (float, `nil` = no reopen): the reading sweep reopens the
  current candidate's proposal (`check: :incomplete, code: "reopened:drift"`, through the
  `AshPromotion.Proposal` behaviour) when shadow drift exceeds it. Run `mix ash.codegen` in the host
  after pulling this change and migrate.
- Evidence is keyed to hashes: a shadow run, check or approval recorded for one artifact hash never
  applies to another. A changed contract digest, candidate hash or release manifest makes recorded
  evidence stale — record new evidence, never widen the old.
- Never coerce `:unknown`. An adapter's `:unknown` goes to the slot's `residual_route` through
  `AshPromotion.Residual`; a residual that cannot answer returns `{:unknown, ref}`, never a guess.
- A shadow evaluation never serves a caller and never applies an effect. Its answers go to the
  `SeamRow.shadow` lane and `[:ash_promotion, :shadow, :diff]` only.
- Purge is soft and only at zero in-flight references. Never call `:code.purge/1` from a Beam-kind
  decoder; `release/2` returns `{:error, :in_flight}` and the sweep retries. A Beam candidate
  prepares in a peer VM the host builder boots — configure `config :ash_promotion, beam_builder:
  Module` (`AshPromotion.Kind.Beam.Builder`); without a builder every Beam candidate refuses at
  prepare.
- A candidate's `acceptance` map is written at `propose` and never edited after `verify`: change the gate
  by proposing a new candidate, not by editing the old gate.
- Telemetry carries case ids only on spans and `SeamRow` rows — never as metric labels.
- Run `mix ash.codegen` in the host after fragment changes; the package ships no migrations of its own.
