# Per-host test timings formatter

`test_timings.ex` is a copy-per-host ExUnit formatter that records how long
each test file took, so `scripts/test_shard.exs` can balance CI shards by
recorded time instead of by file hash (`mix test --partitions`). It is not
compiled or published as part of the `ash_enterprise` hex package: test
infrastructure does not belong in the package boundary. Each host that shards
its suite takes the file, renames the module to its own namespace, and wires
it itself.

## Wiring (two lines per host)

1. **Env var + formatter in `test/test_helper.exs`.** Add the formatter beside
   the CLI one only when the env var names a file; the module reads the var
   itself in `init/1` (ExUnit formatters take no per-formatter opts):

   ```elixir
   case System.get_env("MYHOST_TEST_TIMINGS_OUT") do
     nil ->
       ExUnit.start()

     _out ->
       Code.compile_file("test-timings/test_timings.ex")
       ExUnit.start(formatters: [ExUnit.CLIFormatter, TestTimings])
   end
   ```

   Rename the module (`TestTimings` here) to the host's namespace — e.g.
   `MyHost.TestTimings` — and the env var the module reads in `init/1`
   (ExUnit formatters take no per-formatter opts, so the module reads its own
   var). If the host has extra recorders, merge them the way
   vendorpm-keystone's `test/test_helper.exs` (formatters block, around line
   173) does.

2. **CI:** set the env var on each shard leg to a file the leg uploads as an
   artifact, then have the aggregate job download every leg's JSON, average
   them per file, blend with the previous run, and use the result as the next
   run's `TIMINGS_JSON` input to `scripts/test_shard.exs`. The digest line the
   sharder writes next to each leg's file list is checked across legs by
   `scripts/check-shard-coverage.sh`.

Notes:

* Do **not** run the sharded legs under `--trace` (or `--slowest-modules`,
  which implies it): `--trace` serializes the suite, which destroys the async
  weights the formatter calibrates.
* Timing weights are seconds per leg. A file missing from the JSON weighs the
  median; an empty JSON deals files round-robin. Every file lands in exactly
  one shard regardless — the sharder takes the file list from the tree, never
  from the timings.
