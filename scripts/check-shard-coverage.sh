#!/usr/bin/env bash
# The CI suite's coverage check: the test legs together ran every test file
# exactly once, and all of them dealt from the same plan.
#
#   scripts/check-shard-coverage.sh SHARD_DIR [TEST_DIR]
#
# SHARD_DIR holds what each leg uploaded (`shard-N.txt`, its file list, and
# `shard-N.txt.digest`, written by scripts/test_shard.exs). Fails when
#
#   * a shard number in 1..TOTAL is missing, or legs disagree on TOTAL,
#   * legs disagree on the plan digest (they planned from different timings),
#   * a file appears in two legs, or
#   * the union differs from every *_test.exs under TEST_DIR (default: test).
set -euo pipefail

dir="${1:?usage: check-shard-coverage.sh SHARD_DIR [TEST_DIR]}"
tests="${2:-test}"

shopt -s nullglob
lists=("$dir"/shard-*.txt)
[ ${#lists[@]} -gt 0 ] || { echo "no shard lists in $dir" >&2; exit 1; }

fail=0
err() { echo "ERROR: $*" >&2; fail=1; }

field() { sed -n "s/.*\b$1=\([^ ]*\).*/\1/p" "$2"; }

totals=$(for l in "${lists[@]}"; do field total "$l.digest"; done | sort -u)
plans=$(for l in "${lists[@]}"; do field plan "$l.digest"; done | sort -u)
timings=$(for l in "${lists[@]}"; do field timings "$l.digest"; done | sort -u)

[ "$(echo "$totals" | wc -l)" -eq 1 ] || err "legs disagree on the shard count: $(echo $totals)"
[ "$(echo "$plans" | wc -l)" -eq 1 ] || err "legs planned from different data (plan digests: $(echo $plans); timings digests: $(echo $timings))"

total=$(echo "$totals" | head -1)
for n in $(seq 1 "$total"); do
  [ -f "$dir/shard-$n.txt" ] || err "no file list from shard $n of $total"
done

all=$(cat "${lists[@]}" | sort)
dups=$(echo "$all" | uniq -d)
[ -z "$dups" ] || err "files run by more than one leg:"$'\n'"$dups"

expected=$(find "$tests" -name '*_test.exs' -not -path '*/.*' | sort)
missing=$(comm -13 <(echo "$all" | sort -u) <(echo "$expected"))
extra=$(comm -23 <(echo "$all" | sort -u) <(echo "$expected"))
[ -z "$missing" ] || err "test files no leg ran:"$'\n'"$missing"
[ -z "$extra" ] || err "files a leg ran that are not in the tree:"$'\n'"$extra"

if [ "$fail" -ne 0 ]; then exit 1; fi
echo "shard coverage: $(echo "$expected" | wc -l) test files, each in exactly one of $total legs, one plan ($plans)"
