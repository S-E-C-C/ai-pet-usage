#!/usr/bin/env bash
# Size budget: production Swift lines in the index (Sources/ minus usagecore-tests) must not exceed
# checks/size-budget/budget. Raising the budget is a visible diff in the same commit; lower it after a cut.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

budget_file="checks/size-budget/budget"
budget=$(tr -dc '0-9' <"$budget_file")
[ -n "$budget" ] || { echo "size-budget: $budget_file has no number" >&2; exit 1; }

count=0
while IFS= read -r -d '' f; do
  n=$(git show ":$f" | wc -l)
  count=$((count + n))
done < <(git ls-files -z -- 'Sources/*.swift' ':(exclude)Sources/usagecore-tests/')

[ "$count" -gt 0 ] || { echo "size-budget: counted 0 lines — file list is broken" >&2; exit 1; }

echo "size-budget: $count / $budget production Swift lines"
if [ "$count" -gt "$budget" ]; then
  echo "✗ size-budget: over by $((count - budget)) lines — cut code, or raise $budget_file in this commit" >&2
  exit 1
fi
if [ "$count" -lt "$budget" ]; then
  echo "size-budget: $((budget - count)) under — lower $budget_file to $count to lock in the cut"
fi
