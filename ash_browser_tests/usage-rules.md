# Rules for working with ash_browser_tests

Real-browser tests for Phoenix and Ash applications, test-only. The README is the
reference; these are the rules an agent most often needs.

## Selecting journey tests

`use AshBrowserTests.Journeys` tags every generated test from its journey's
declaration. Select subsets with `mix test --only`; never keep a list of journey
names or tags in config or scripts by hand.

| To run | Write |
|---|---|
| one journey, every locale | `mix test --only journey:offboard_a_leaver` |
| one locale | `mix test --only locale:fr` |
| one purpose (`AshJourneys.Purpose`) | `mix test --only journey_purpose=acceptance` |
| every journey with an id under a tagged metadata key | `mix test --only proves=AC2` |
| several of these (their union) | `mix test --only proves=AC2 --only proves=AC3` |

- Metadata becomes tags only for the keys the test module names:
  `use AshBrowserTests.Journeys, ..., tag_metadata: [:proves, :walks]`. Without
  `tag_metadata:` no metadata is a tag.
- A key with several values is one boolean tag per value, named `"<key>=<value>"`.
  Write `--only proves=AC2`, with `=`. `--only proves:AC2`, with `:`, selects
  nothing: ExUnit's `key:value` form compares a single value.
- A single value is tagged exactly like a list of one (`proves: "AC2"` and
  `proves: ["AC2"]` both give `"proves=AC2": true`).
- A value under a tagged key is an id (a non-empty string, an atom or an integer,
  without a `:`) or a list of ids. A map, keyword list, nested list, `nil` or
  float fails the test module's compilation. Put ids under their own flat key
  rather than tagging a key that holds objects.
- `journey` is the journey's name. The `{module, name, locale}` a test runs is
  `journey_ref`.
- `--only` makes the run fail when nothing matches, so a misspelled id is a red
  run, not a silent empty one.
