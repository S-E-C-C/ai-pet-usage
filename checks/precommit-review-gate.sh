#!/usr/bin/env bash
# Pre-commit gate: executable checks + dual-family review (gpt-6.1-sol + grok-4.7).
#
# Usage:
#   bash checks/precommit-review-gate.sh              # checks only (default)
#   PRE_COMMIT_REVIEW=1 bash checks/precommit-review-gate.sh   # + sol + grok-4.7 PROCEED
#
# Panel raters (optional, findings enrichment only — not ship authority):
#   codex, agy, grok, opencode, nim, typesafe — set PANEL_REVIEW=1 with dispatch.py on PATH.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=lib/verdict-parser.sh
source "$ROOT/checks/lib/verdict-parser.sh"
ART="$ROOT/checks/.artifacts"
mkdir -p "$ART"
cd "$ROOT"

# CLT-only hosts: skip full usagecore-tests **run** (compile still in widget-golden/project) and app bundle.
export SKIP_USAGE_TESTS_RUN="${SKIP_USAGE_TESTS_RUN:-1}"
export SKIP_APP_BUILD="${SKIP_APP_BUILD:-1}"

STAGED_ONLY="${PRE_COMMIT_PACKET_STAGED_ONLY:-0}"
# Staged-only reviews the index, but Phase 1 builds and tests the working tree: they must be the same.
staged_tree_matches_worktree() {
  if ! git diff --quiet; then
    echo "staged-only: unstaged changes to tracked files (stage or stash them so the tested tree is the reviewed index):" >&2
    git diff --name-only >&2
    return 1
  fi
  local untracked hidden
  untracked="$(git ls-files --others --exclude-standard)" || { echo "staged-only: git ls-files --others failed" >&2; return 1; }
  if [ -n "$untracked" ]; then
    echo "staged-only: untracked files would be built and tested but not reviewed (add, ignore or move them):" >&2
    printf '%s\n' "$untracked" >&2
    return 1
  fi
  # assume-unchanged (lowercase tag) / skip-worktree (S) entries hide working-tree edits from git diff.
  local listing
  listing="$(git ls-files -v)" || { echo "staged-only: git ls-files failed" >&2; return 1; }
  hidden="$(printf '%s\n' "$listing" | LC_ALL=C grep -E '^[a-zS] ' || true)"
  if [ -n "$hidden" ]; then
    echo "staged-only: files marked assume-unchanged or skip-worktree hide edits from this check:" >&2
    printf '%s\n' "$hidden" >&2
    return 1
  fi
}
if [ "$STAGED_ONLY" = "1" ]; then
  # Refuse before any build or reviewer call.
  if git diff --cached --quiet; then
    echo "staged-only: nothing is staged; refusing an empty review packet" >&2
    exit 1
  fi
  staged_tree_matches_worktree || exit 1
  STAGED_TREE="$(git write-tree)" || { echo "staged-only: git write-tree failed (unmerged entries?)" >&2; exit 1; }
  STAGED_HEAD="$(git rev-parse HEAD)"
fi

echo "== Phase 1: ground-truth gates =="
bash checks/run-all.sh

if [ "$STAGED_ONLY" = "1" ]; then
  # Nothing may change while Phase 1 runs (editor, agent, a commit, or a build step rewriting tracked files).
  if [ "$(git rev-parse HEAD)" != "$STAGED_HEAD" ] || [ "$(git write-tree)" != "$STAGED_TREE" ]; then
    echo "staged-only: HEAD or the index changed during Phase 1; re-run the gate" >&2
    exit 1
  fi
  staged_tree_matches_worktree || { echo "staged-only: working tree changed during Phase 1; re-run the gate" >&2; exit 1; }
fi

echo "== Phase 2: findings packet =="
# Prefer branch delta vs main (clean tree still produces a packet); fall back to index + worktree.
BASE_REF="${PRE_COMMIT_BASE_REF:-origin/main}"
DIFF_MAX_LINES="${PRE_COMMIT_DIFF_LINES:-400}"
SECURITY_PATHS=(
  Sources/UsageCore/SharedMirrorGate.swift
  Sources/UsageCore/WidgetSnapshot.swift
  Sources/UsageCore/PrivacyRedaction.swift
  Sources/UsageCore/GrokQuota.swift
  Extensions/AIPetUsageWidget/UsageTimelineProvider.swift
)
# L0 CLI / tests — always embed full file when new or changed (untracked files omit from git diff HEAD).
L0_PACKET_PATHS=(
  Sources/UsageCore/UsageCLIJSON.swift
  Sources/usagecore-tests/UsageCLIJSONTests.swift
)
PACKET_FOCUS_PATHS=("${SECURITY_PATHS[@]}" "${L0_PACKET_PATHS[@]}")
USE_BRANCH_DIFF=0
if [ "$STAGED_ONLY" = "1" ]; then
  # Diff the saved HEAD and index tree (checked before and after Phase 1), not the live index.
  DIFF_HEAD="$(git diff --name-only "$STAGED_HEAD" "$STAGED_TREE" 2>/dev/null | head -80 || true)"
  STAT="$(git diff --stat "$STAGED_HEAD" "$STAGED_TREE" 2>/dev/null || true)"
  # Deleted files are listed by name only: their old text tells a reviewer nothing the stat does not.
  DIFF_PATCH="$(git diff -M --irreversible-delete "$STAGED_HEAD" "$STAGED_TREE" 2>/dev/null | head -n "$DIFF_MAX_LINES" || true)"
  PACKET_SCOPE="Staged index vs HEAD (slice review)"
  DIFF_RANGE="HEAD"
elif git rev-parse --verify "$BASE_REF" >/dev/null 2>&1; then
  USE_BRANCH_DIFF=1
  DIFF_RANGE="${BASE_REF}...HEAD"
  DIFF_HEAD="$(git diff --name-only "$DIFF_RANGE" 2>/dev/null | head -80 || true)"
  STAT="$(git diff --stat "$DIFF_RANGE" 2>/dev/null || true)"
  DIFF_PATCH="$(git diff "$DIFF_RANGE" 2>/dev/null | head -n "$DIFF_MAX_LINES" || true)"
  PACKET_SCOPE="Branch vs ${BASE_REF} (merge-base...HEAD)"
else
  {
    git diff --cached --name-only
    git diff --name-only
  } 2>/dev/null | sort -u | head -80 >"$ART/.diff-names.tmp"
  DIFF_HEAD="$(cat "$ART/.diff-names.tmp" 2>/dev/null || true)"
  STAT="$( { git diff --cached --stat; git diff --stat; } 2>/dev/null || true)"
  DIFF_PATCH="$( { git diff --cached; git diff; } 2>/dev/null | head -n "$DIFF_MAX_LINES" || true)"
  PACKET_SCOPE="Staged + unstaged changes"
  rm -f "$ART/.diff-names.tmp"
fi

SECURITY_DIFF=""
for path in "${PACKET_FOCUS_PATHS[@]}"; do
  # Staged-only: a staged deletion has no file on disk but still has a diff to show.
  if [ "$STAGED_ONLY" != "1" ] && [ ! -e "$path" ]; then continue; fi
  if [ "$STAGED_ONLY" = "1" ]; then
    chunk="$(git diff "$STAGED_HEAD" "$STAGED_TREE" -- "$path" 2>/dev/null || true)"
  elif [ "$USE_BRANCH_DIFF" = "1" ]; then
    chunk="$(git diff "$DIFF_RANGE" -- "$path" 2>/dev/null || true)"
  else
    chunk="$( { git diff --cached -- "$path"; git diff -- "$path"; } 2>/dev/null || true)"
  fi
  [ -n "$chunk" ] || continue
  SECURITY_DIFF="${SECURITY_DIFF}

### \`${path}\`
\`\`\`diff
${chunk}
\`\`\`"
done

if [ "$STAGED_ONLY" = "1" ]; then
  WORKTREE_STAT="$(git diff --stat "$STAGED_HEAD" "$STAGED_TREE" 2>/dev/null || true)"
  WORKTREE_PATCH="(staged slice only — see patch above)"
else
  WORKTREE_STAT="$(git diff HEAD --stat 2>/dev/null || true)"
  WORKTREE_PATCH="$(git diff HEAD 2>/dev/null | head -n "$DIFF_MAX_LINES" || true)"
fi

packet_file_text() {
  local path="$1"
  if [ "$STAGED_ONLY" = "1" ]; then
    git show "$STAGED_TREE:$path" 2>/dev/null || return 1
  else
    cat "$path"
  fi
}

SUPPLEMENT=""
for path in "${PACKET_FOCUS_PATHS[@]}"; do
  [ -f "$path" ] || continue
  worktree_diff="$(git diff HEAD -- "$path" 2>/dev/null || true)"
  if [ "$STAGED_ONLY" = "1" ]; then
    cached_diff="$(git diff "$STAGED_HEAD" "$STAGED_TREE" -- "$path" 2>/dev/null || true)"
  else
    cached_diff="$(git diff --cached HEAD -- "$path" 2>/dev/null || true)"
  fi
  tracked=0
  git ls-files --error-unmatch "$path" >/dev/null 2>&1 && tracked=1
  include=0
  if [ "$STAGED_ONLY" = "1" ]; then
    [ -n "$cached_diff" ] && include=1
  elif [ -n "$worktree_diff" ] || [ -n "$cached_diff" ] || { [ "$tracked" -eq 0 ] && [ -f "$path" ]; }; then
    include=1
  fi
  if [ "$include" -eq 1 ]; then
    body="$(packet_file_text "$path" 2>/dev/null || true)"
    [ -z "$body" ] && continue
    src_label="working tree"
    [ "$STAGED_ONLY" = "1" ] && src_label="git index (staged)"
    SUPPLEMENT="${SUPPLEMENT}

### Full file: \`${path}\` (${src_label}; branch diff may be empty)
\`\`\`swift
${body}
\`\`\`"
  fi
done

UNTRACKED_SWIFT=""
if [ "$STAGED_ONLY" = "1" ]; then
  UNTRACKED_SWIFT="(omitted in staged-only packet)"
fi
while IFS= read -r path; do
  [ "$STAGED_ONLY" = "1" ] && break
  [ -z "$path" ] || [ ! -f "$path" ] && continue
  case "$path" in
    *.swift)
      UNTRACKED_SWIFT="${UNTRACKED_SWIFT}

### Untracked: \`${path}\`
\`\`\`swift
$(cat "$path")
\`\`\`"
      ;;
  esac
done < <(git ls-files --others --exclude-standard 2>/dev/null || true)

GATE_NOTES="Phase 1 this run: SKIP_USAGE_TESTS_RUN=${SKIP_USAGE_TESTS_RUN:-1}, SKIP_APP_BUILD=${SKIP_APP_BUILD:-1} (full precommit: both 0)."
SLICE_HEADING="Working tree vs HEAD (uncommitted fixes — authority over branch diff)"
if [ "$STAGED_ONLY" = "1" ]; then
  SLICE_HEADING="Staged index vs HEAD (slice review — matches git index)"
fi

PACKET="$ART/precommit-packet-$(date -u +%Y%m%dT%H%M%SZ).md"
cat >"$PACKET" <<EOF
# Pre-commit packet (AI Pet Usage)

## Scope
${PACKET_SCOPE} — AI Pet Usage (menu-bar meter + optional macOS widget).

## Ground truth
- checks/run-all.sh: GREEN (this run)
- ${GATE_NOTES}

## Changed files (sample)
\`\`\`
${DIFF_HEAD:-"(no diff vs ${BASE_REF:-working tree})"}
\`\`\`

## Diff stat
\`\`\`
${STAT:-"(empty)"}
\`\`\`

## Patch (first ${DIFF_MAX_LINES} lines)
\`\`\`diff
${DIFF_PATCH:-"(no patch)"}
\`\`\`

## Security / widget focus (full file diffs)
${SECURITY_DIFF:-"(no changes in focus paths)"}

## ${SLICE_HEADING}
\`\`\`
${WORKTREE_STAT:-"(clean)"}
\`\`\`
\`\`\`diff
${WORKTREE_PATCH:-"(no uncommitted diff)"}
\`\`\`

## Security focus — full files (when absent from branch diff)
${SUPPLEMENT:-"(included in diffs above)"}
${UNTRACKED_SWIFT:-}

## Review contract
First standalone line must be exactly \`PROCEED\` or \`FIX\` (gate scans body; preamble above that line is OK).
Then list findings as \`(reviewer, F#): claim — evidence — severity\`.

### Static findings (machine)
- F1: Widget snapshot must stay share-safe (no paths / secrets in JSON).
- F2: Sandboxed widget reads App Group when signed with a team; ad-hoc uses per-UID \`/Users/Shared/AIPetUsage/<uid>/\` mirror (see docs/macOS_WIDGET.md).
- F3: Nim and TypeSafe AI are **not** wired as providers; widget order documents Codex/AG/Grok/OC only.
- F4: Widget extension builds via \`macOS/AIPetUsageWidget.xcodeproj\` and \`Scripts/build-widget-extension.sh\` (embedded in \`Scripts/build-app.sh\` unless SKIP_WIDGET=1).
- F5: Efficiency path — \`refresh(todayChrome:)\` must keep limits/today totals accurate; \`preservingTodayAnalytics\` only carries chart slices; lazy dashboard tabs must not skip visible tab refresh (\`docs/EFFICIENCY_PROGRAM.md\`).

## Gate reviewers (authority)
- **gpt-6.1-sol** (codex family)
- **grok-4.7** (xAI)

Panel raters (non-authoritative when PANEL_REVIEW=1): codex, agy, grok, opencode, nim, typesafe (typesafe routed via nim dispatch).

## Product notes (Grok meter)
- (Owner decision 2027-01-01, supersedes Track A 2026-08-10) \`creditUsagePercent\` is Grok's weekly usage %, the same figure the Grok CLI's \`/usage\` shows as its weekly limit. Grok has no 5h quota.
- It maps to the weekly **chrome column** only. A % read from the local log keeps \`.high\`/\`.stale\` confidence like other providers' log readings; only the opt-in network reading is shown as \`.estimated\`, on the menu chrome only (docs/DATA_SOURCES.md).
- Token \`todayActivityPercent\` is **not** copied into weekly when no official quota.
EOF
echo "Wrote $PACKET"

if [ "${PRE_COMMIT_REVIEW:-0}" != "1" ]; then
  echo "Phase 3 skipped (set PRE_COMMIT_REVIEW=1 for sol + grok gate)"
  exit 0
fi

DISPATCH="${DISPATCH_PY:-$HOME/.claude/lib/dispatch.py}"
if [ ! -f "$DISPATCH" ]; then
  echo "PRE_COMMIT_REVIEW=1 but dispatch.py not found at $DISPATCH" >&2
  exit 1
fi

review() {
  local tool="$1" model="$2" tag="$3" role="${4:-$tag}"
  local prompt="$ART/review-prompt-${tag}.md"
  local timeout="${DISPATCH_TIMEOUT:-900}"

  cat >"$prompt" <<PROMPT
$(cat "$PACKET")

---

You are a pre-commit gate reviewer ($role). No tools. Read the packet above.
Respond with exactly one line first: PROCEED or FIX (nothing else on line 1).
Then list findings as (reviewer, F#): claim — evidence — severity.
PROMPT

  rm -f "$ART/${tag}-final.txt" "$ART/${tag}-out.txt" "$ART/${tag}-result.json"

  local rc=0
  python3 "$DISPATCH" "$tool" \
    --model "$model" \
    --prompt-file "$prompt" \
    --outdir "$ART" \
    --name "$tag" \
    --cwd "$ROOT" \
    --timeout "$timeout" \
    --sandbox read-only \
    >"$ART/dispatch-${tag}.log" 2>&1 || rc=$?

  if [ "$rc" -ne 0 ]; then
    echo "review $tag: dispatch exit $rc (see $ART/dispatch-${tag}.log)" >&2
    echo "fix"
    return 0
  fi

  local body=""
  if [ -f "$ART/${tag}-final.txt" ]; then
    body="$ART/${tag}-final.txt"
  elif [ -f "$ART/${tag}-out.txt" ]; then
    body="$ART/${tag}-out.txt"
  else
    echo "fix"
    echo "review $tag: no output (dispatch rc=$rc, see $ART/dispatch-${tag}.log)" >&2
    return 0
  fi

  local verdict
  verdict="$(parse_verdict <"$body")"
  echo "${verdict:-fix}"
}

if [ "${PANEL_REVIEW:-0}" = "1" ]; then
  echo "== Phase 3a: panel ratings (non-authoritative) =="
  while IFS='|' read -r tool model tag role; do
    [ -n "$tool" ] || continue
    role="${role:-$tag}"
    verdict="$(review "$tool" "$model" "$tag" "$role" || echo error)"
    echo "  panel $tag → $verdict"
  done <<'PANEL'
codex|gpt-5.6-luna|panel-codex|Codex implementer
agy|gemini-4-neon-high|panel-agy|Antigravity agy (findings)
grok|grok-4.7|panel-grok|Grok
opencode|opencode/glm-5.3-flash-free|panel-opencode|OpenCode
nim|nvidia/z-ai/glm-5.3-flash|panel-nim|NIM
nim|nvidia/z-ai/glm-5.3-flash|panel-typesafe|TypeSafe AI lens
PANEL
fi

echo "== Phase 3b: gate reviewers (authority) =="
SOL="$(review codex gpt-6.1-sol gate-sol "gpt-6.1-sol authority" || echo fix)"
GROK_MODEL="${PRE_COMMIT_GROK_MODEL:-grok-4.7}"
GROK="$(review grok "$GROK_MODEL" gate-grok "grok-4.7 authority" || echo fix)"
echo "  sol:  $SOL"
echo "  grok: $GROK"

case "$SOL" in
  proceed) ;;
  *) echo "GATE RED: gpt-6.1-sol did not PROCEED (see $ART/gate-sol-out.txt or $ART/gate-sol-final.txt)"; exit 1 ;;
esac
case "$GROK" in
  proceed) ;;
  *) echo "GATE RED: $GROK_MODEL did not PROCEED (see $ART/gate-grok-out.txt)"; exit 1 ;;
esac
echo "GATE GREEN: dual-family PROCEED"