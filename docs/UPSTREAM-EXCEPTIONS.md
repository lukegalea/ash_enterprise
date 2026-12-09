# Upstream exceptions

Code or UI that stays below its placement step on purpose. The rule is
[ADR 0070](adr/0070-upstream-first-placement.md), section 8. No row, no merge.

One row per item. A workaround for a dependency bug does not go here: it goes in
[BLEEDING-EDGE.md](BLEEDING-EDGE.md) section 3.

| Path | Step skipped | Reason | Upstream issue or PR | Owner | Exit condition | Remove by | Added |
|---|---|---|---|---|---|---|---|
| `lib/ash_enterprise/system_one/splits.ex` | Step 2 (`ash_judgments`) | Enforces the ADR 0041/0047 four-way split disjointness in the host before multi-candidate induction runs, while `ash_judgments` lacks split columns and split checks in `Calibration.verify/3`. | Planned upstream PR on lukegalea/ash_judgments (spec in [plans/ash-induction.md](plans/ash-induction.md) §Gate 0) | lukegalea | `ash_judgments` ships `split_manifest` / `optimise_split_hash` on `Calibration.Fragment` and a disjointness check in `Calibration.verify/3`, and this repo bumps the pin | 2027-03-31 | 2026-12-08 |

Columns:

- **Path:** the file or module that is the exception.
- **Step skipped:** the placement step it should have used (1 to 4, or U1 to U3 for UI).
- **Reason:** what was tried and why upstream is wrong or too early. "It was faster" is not a reason.
- **Upstream issue or PR:** a link. A row added under ADR 0070 section 7 (d) links the open draft PR.
- **Owner:** the person who merged the change that added the row.
- **Exit condition:** what must be true for the row to go away.
- **Remove by:** a date (YYYY-MM-DD). For a section 7 (d) row, no later than the package's next pin bump here.
- **Added:** YYYY-MM-DD. For a section 7 (d) row, the day the row was added.

Only a step-4 or U3 item that is truly domain may leave "Exit condition" and "Remove by" empty.
