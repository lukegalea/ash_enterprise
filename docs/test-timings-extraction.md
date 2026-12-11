# Test-timings sharding: extraction into ash_enterprise (ADR 0070 gap note)

Three hosts now carry the same machinery — sharding a test suite by recorded
per-file timings instead of `mix test --partitions`' file hashing, which
ignores durations and lets one slow partition set the wall clock:

1. **vendorpm-keystone**: `lib`-adjacent formatter
   (`test/support/test_timings.ex`) + `scripts/test_shard.exs` (the
   LPT-first sharder) + `scripts/check-shard-coverage.sh`.
2. **ash_enterprise**: `scripts/ci-shard.exs` — an older variant with a
   subcommand CLI (`files`/`check`/`plan`/`timings`), timings rebuilt from
   `--slowest-modules` log parsing, no coverage digest.
3. **vendorpm-bos** (#63): a port of keystone's pair.

This PR makes **ash_enterprise the shared home** (the "second use, move it up"
step of ADR 0070's 0/1/N rule): keystone's sharder and coverage check moved
here genericized (no `VendorpmKeystone.WorldCase`/`SharedWorld` logic; neutral
naming; keystone's positional CLI contract `SHARD TOTAL [TIMINGS_JSON]
[LIST_OUT]` kept), and keystone's timings formatter moved here as a
copy-per-host module under `test-timings/`.

## Why `test-timings/` and not `lib/ash_enterprise/test_timings.ex`

`lib/` is the published hex package. The formatter is test infrastructure of
the *host*, not a library capability of the engine: it reads ExUnit events,
writes a JSON file, and every host wants its own module name and env var.
Shipping it inside `ash_enterprise` would put CI tooling into every consumer's
dependency tree. Hence a top-level `test-timings/` directory (plain module +
README describing the two-line per-host wiring, with vendorpm-keystone's
`test/test_helper.exs` as the live example).

## Intended upstream: a standalone hex package, `mix_test_timings`

The natural end state is a small hex package — working name
**`mix_test_timings`** — exposing the formatter (as `MixTestTimings.Formatter`
or a behaviour-level host-supplied variant), the sharder (as a mix task or an
escript) and the coverage check. Proposal: open it **when a fourth consumer
appears**. Three copies inside one org with one shared home is under the bar
for a published package; a fourth means the API is stable enough to freeze.

## Consumer follow-up

After this merges: vendorpm-keystone deletes `scripts/test_shard.exs` +
`scripts/check-shard-coverage.sh` and its `test/support/test_timings.ex`
copy, and consumes AE's (the formatter stays per-host by design — only its
upstream-of-truth moves here); vendorpm-bos' #63 port does the same.
