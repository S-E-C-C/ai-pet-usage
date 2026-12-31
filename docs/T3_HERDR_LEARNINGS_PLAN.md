# T3 / Herdr learnings — product & gates (draft)

**Status:** Accepted (2026-12-20). This doc got PROCEED from gpt-6.1-sol (r4), grok-4.7 (r3) and gemini-4-neon-high (r3) as a plan review. The shipped L0 code then had a full two-stage review (2026-12-21) that asked for fixes; they landed in `6c350f5`…`6f2c98d`, and this parser section was rewritten to match the stricter parser from `1313dd9`.  
**Scope:** Borrow UX and automation patterns from [T3 Code](https://t3.codes/docs/usage) and the [Herdr](https://herdr.dev/) ecosystem **without** runtime dependency, cloud pooling, or multiplexer scope.  
**Does not replace:** [IMPROVEMENT_PLAN.md](IMPROVEMENT_PLAN.md) north star (S1 ≤100 MB **release** after **Track 3** parity; ledger JSONL authority).  
**Related:** [DATA_BOUNDARY.md](DATA_BOUNDARY.md), [EFFICIENCY_PROGRAM.md](EFFICIENCY_PROGRAM.md), `checks/precommit-review-gate.sh`, `checks/review-verdict-fixtures.sh`.

---

## Executive summary

1. **Stay a local-first menu-bar ledger** — deepen glanceable limits/tokens; do not host agents.
2. **One offline JSON contract** — `aipet usage --json --schema 2` mirrors on-disk state (today only in L0).
3. **Defer hard classification** — L0 uses `scope: all` (ledger totals already ingested); coding-vs-all and T3-style exclusions land in **L1** when decode rules exist.
4. **Efficiency rail** — cache/API-$ rows follow in L1+; always labeled estimate + `prices_as_of`.
5. **Gates** — strict fail-closed verdict parser (documented below) + fixture suite in `checks/project.sh`.

**Refuse:** multiplexer, in-app plugins, hosted account pooling, silent remote price fetch, any new `aipet` network path.

---

## Verdict parser contract (precommit gate)

Applies to `checks/precommit-review-gate.sh` and `checks/review-verdict-fixtures.sh`. Strict allowlist; anything it does not recognise is `fix`. Reviewers are told to put exactly `PROCEED` or `FIX` on the first line.

1. The **verdict line** is the first line containing "proceed" or "fix" not touching another letter, in any case ("proceeding" or "fixed" do not count; `fix2` or `proceed_now` do). Earlier lines without either word are tolerated as preamble.
2. **`proceed` only** when that line, trimmed, is exactly uppercase `PROCEED`, with any number of `*`, `_` or backtick characters before and after it (they need not match: `*PROCEED_` passes), then at most one `.` after those (`**PROCEED**.` passes, `**PROCEED.**` does not). Surrounding spaces, a trailing `\r`, and a BOM at the very start of the output (only there) are ignored. Lowercase `proceed`, labels (`Verdict: PROCEED`), checkboxes, quotes, emoji, `DO NOT PROCEED`, `PROCEED with nits` → `fix`.
3. **Any line anywhere blocks** (→ `fix`) when it has an uppercase `FIX`/`FIXES` token; starts or ends with fix/fixes in any case (after stripping non-letters and a checked `[x]`); or has a verdict-type label (verdict, decision, status, result, reflection, recommendation, conclusion, outcome, assessment), optionally then "is", followed by fix/fixes. So a later `Final verdict: Fix` beats a first-line `PROCEED`.
4. Empty output, or no verdict line → `fix`.

Known limits (threat model: cooperating reviewers with sloppy formatting, not adversarial prose): the parser does not catch a verdict split across lines (`DO NOT` then `PROCEED`), nor, after an exact `PROCEED` line, a mid-sentence reversal that is not all-caps (`we should Fix this first`), or a review that asks for changes without the word fix in a blocking form (`do not merge yet`). A `PROCEED` review whose text contains an uppercase `FIX` (for example one discussing this parser) blocks; that costs a re-run, never a bypass.

Implementation: `checks/lib/verdict-parser.sh` sourced by `precommit-review-gate.sh` and `checks/review-verdict-fixtures.sh` (no duplicated awk). The fixture suite (run by `checks/project.sh`) is the authoritative list. Representative outcomes:

| Case | Outcome |
|------|---------|
| Empty body | `fix` |
| Preamble that mentions neither word, then `PROCEED`, then findings | `proceed` |
| `PROCEED` line 1, then findings only | `proceed` |
| `**PROCEED**` or `` `PROCEED` ``, optional trailing `.` | `proceed` |
| Lowercase `proceed.` (with or without CRLF) | `fix` |
| Preamble mentioning "proceed" (`I will proceed to review.`), then `PROCEED` | `fix` |
| `Verdict: PROCEED`, `PROCEED with nits`, `DO NOT PROCEED` | `fix` |
| Standalone `FIX` only | `fix` |
| `PROCEED` then a later `FIX` or `Final verdict: Fix` | `fix` |
| No verdict line | `fix` |

---

## Phased roadmap (calendar parallel to IMPROVEMENT_PLAN; L2 **blocked** on Track 3)

| Phase | Window | Product | CLI | Gates | Merge blockers |
|-------|--------|---------|-----|-------|----------------|
| **L0** | Week 1 | **Minimal strip** in menu popover *(shipped: `UsageCLIJSON`, `aipet usage --json`, menu strip)*: today totals + official/estimated limits + separate staleness for tokens vs limits; `scope: all` only | `aipet usage --json --schema 2` — **today local**, read-only App Support state, **no flags that touch network or rescan JSONL** | Parser + `review-verdict-fixtures.sh` via `checks/project.sh` | usagecore-tests; efficiency gate; two-stage pre-commit review (both stages PROCEED) |
| **L1** | Weeks 2–4 | Opt-in low-quota toasts; estimate vs official badges; coding-vs-all scope; cache row; `--warn-below` | Document schema v1 in `docs/`; extended redaction suite | Golden snapshot + extra negative cases | sol + grok per PR |
| **L2** | After **Track 3 parity** (not calendar alone) | ≤90-day rollup heatmap from **single** projection store (same Track 3 SQLite/file — no second rollups DB) | Rollup export via `aipet report` / JSON | Fuzz JSONL + dedup ledger golden | **No** `S1_BUDGET_MB=100` until IMPROVEMENT_PLAN P3; no multi-day raw scans in monitor-only RAM |

---

## L0 minimum (one week — mandatory vs deferred)

| Ship in L0 | Defer to L1+ |
|------------|----------------|
| Verdict parser + fixtures in `project.sh` | `--since`, `--provider`, `--warn-below` |
| `aipet usage --json --schema 2` (offline; fields below) | Coding-only session classification |
| Popover strip (today, `scope: all`) | Cache savings row / API-$ strip |
| | Multi-day window selector |

### `aipet usage --json --schema 2` (L0 fields)

**Data path (same as `aipet status` without `--refresh`):** load `UsageCoordinator` read-only from `Persistence.dataDir` (`~/Library/Application Support/AIPetUsage/` or `AIPET_DATA_DIR`) using on-disk `ledger.jsonl`, `limits-state.json`, and `scan-state.json` — **no** provider log rescan in L0. Today totals come from the in-memory dashboard/`LimitEngine` **today** slice after that load (local calendar day, same as the Today tab). `aipet usage --json` is a stable field subset of that snapshot, not a second accounting path. Missing ledger → zero totals; missing limits → `kind: unavailable`; exit 0.

- `schema_version`, `generated_at`, `date_local` (today window label), `scope` (`all`), `prices_as_of`
- `totals`: `{ input, output, cache_read, cache_write }` for today (from loaded ledger state)
- `providers[]`: `id`, `limit` with `kind` (`"official"`, `"estimated"`, `"stale"` — an older official reading, value kept; added 2026-12-21, earlier builds reported it as `"estimated"` — or `"unavailable"`), `used_percent` (0–100 integer or `null`), `window` (`"5h"`, `"week"` or `"month"` — the window `used_percent` came from; `null` when it is `null`; `"month"` is for monthly-only rows such as the Cursor plan quota, which the offline CLI cannot read today), `token_staleness_sec`, `limit_observed_staleness_sec` (both omitted when unknown)
- **All flags offline** — never triggers provider refresh or HTTP.
- L0 adds a **minimal** JSON redaction test (no paths/titles in default output).

---

## Privacy & efficiency invariants

- **All** default JSON and widget payloads: no repo paths, session titles, emails, account IDs, provider endpoint URLs, or raw error strings.
- L1 adds automated **negative** fixtures proving redaction.
- L2 rollups only after Track 3 projection exists; heatmap reads bounded aggregates, not full `events[]`.
- No auto-fetch pricing over network.

---

## Review record

| Round | sol | grok | agy | Notes |
|-------|-----|------|-----|-------|
| 1 | FIX | FIX | FIX | Parser ambiguity, L0 overload, L2 vs Track 3 |
| 2 | FIX | FIX | FIX | Stale table row; inlined awk — addressed in r3 packet |
| 3 | FIX | PROCEED | PROCEED | sol: L0 totals source undefined |
| 4 | PROCEED | (r3) PROCEED | (r3) PROCEED | sol r4: L0 coordinator read-only path |

`PLAN_COMPLETE`
