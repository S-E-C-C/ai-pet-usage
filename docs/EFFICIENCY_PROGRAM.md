# Efficiency program — &lt;100 MB phys footprint, 100% usage accuracy

Reference class: **OpenBot** ([openbot.run](https://openbot.run)) — **quota rail** (5h / weekly %) separate from **SQLite delta analytics**; headline tokens exclude repeated cache reads where documented.

This app keeps a **durable ledger** (correctness source of truth). The program shrinks **hot-path work** and **resident set** without changing ingest semantics, event IDs, dedup, or limit math.

## North-star scenarios (measure with Activity Monitor **Memory** = `phys_footprint`)

| Scenario | Target (v1) | Notes |
|----------|-------------|--------|
| **S1** Monitor-only, dashboard **closed**, 4 providers enabled, typical 30d ledger, idle after startup | **≤ 100 MB** | Menu bar + FSEvents; no pet window |
| **S2** S1 + 10 concurrent project sessions writing logs (synthetic) | **≤ 120 MB**, p95 refresh **&lt; 400 ms** | Coalesced debounce |
| **S3** Dashboard open on **Limits** or **Projects** (not Today) during S2 | **≤ 140 MB** | Lazy tab reload |
| **S4** Full pet + dashboard **Today** during S2 | Best effort; charts are explicit opt-in | Heaviest by design |

Accuracy means: same events ingested as today, same totals for Today/Limits/Projects after any refresh, and existing parser/ledger tests stay green.

## Architecture tracks (OpenBot-aligned)

1. **Rail path (done / in progress)** — `refresh(todayChrome:)` + `preservingTodayAnalytics` + **lazy dashboard tab** reload. Limits, snapshots, today totals, burn rates stay on every refresh; hourly / top projects / model rows only when Today is visible.
2. **Ingest path (next)** — `FileListingCache` on Codex, Claude, Grok; provider-scoped refresh after FSEvents (periodic full reconcile).
3. **Resident history (hard)** — bounded rollups (SQLite or incremental counters) for dashboards; ledger remains authoritative on disk for export/reindex.

## Gates

- `checks/efficiency-gate/` — walk-count / contract tests (`DashboardTodayChromeTests`).
- `AIPET_P2_BENCH=1` — peak footprint A/B for compaction guard (`MemoryP2GuardBenchmark`).
- **S1 RSS (local/CI):**
  ```bash
  bash Scripts/measure-s1-footprint.sh
  S1_BUDGET_MB=100 bash Scripts/measure-s1-footprint.sh   # release only: exit 1 if over, 2 if build/ledger metadata is missing
  ```
  Uses `dist/AI Pet Usage.app` (release; `SKIP_APP_BUILD=0` rebuilds it) or falls back to a debug SwiftPM `AIPetUsage`. Sets `AIPET_DATA_DIR` to a temp tree (monitor-only settings); the ledger is filled from this machine's real provider logs. The JSON is kept in `checks/.artifacts/s1-footprint-<UTC>.json` (override with `S1_OUT_JSON`) and records `phys_footprint_mb`, `build_config` (the authority, not the binary's location), `binary_path`, `binary_sha256`, `binary_mtime`, `checkout_git_rev`, `checkout_git_dirty` (the checkout, not the binary's source), `ledger_event_lines` (`null` = no ledger file), `providers` (enabled, not necessarily contributing) and `fixture_seed` (`null` until a seeded fixture exists). With `SKIP_APP_BUILD=1` (default) an existing `dist/` bundle is measured as-is: compare `binary_mtime` with your last change, or pass `SKIP_APP_BUILD=0`. `S1_OUT_JSON` relative paths are taken from the repo root.
- Pre-commit: `PRE_COMMIT_REVIEW=1 bash checks/precommit-review-gate.sh` — **gpt-6.1-sol** + **grok-4.7** authority.

### Debug vs release targets

| Build | What the number means | Budget |
|-------|-----------------------|--------|
| `build_config=debug` | Not authoritative (trend only) | `S1_BUDGET_MB` is **never enforced** (prints "not enforced", exit 0) |
| `build_config=release` | The number the S1 target applies to | `S1_BUDGET_MB` enforced: exit 1 if over |
| missing / unknown, or empty ledger | Measurement error (e.g. a bundle built before `build_config` existed) | exit 2 |

Baseline (2026-12-18, release bundle, 12,150 ledger lines, four providers): **483 MB**, one run each on two builds (482 and 483 MB). Caveat: each run starts from an empty data dir, ingests every log and samples 10 s later, so this is cold ingest, not a steady-state "typical 30-day ledger", and may include ingest high-water memory. Even so, the gap to 100 MB is real on release, not a debug artifact. Earlier runs always fell back to debug because the script looked for the wrong binary name. CI must not set `S1_BUDGET_MB=100` until Track 3 lands (see `IMPROVEMENT_PLAN.md`).

**Track 2 backlog:** `docs/TRACK-2-ingest.md`

## Panel reviews (design / PR packets)

For efficiency PRs, optional `PANEL_REVIEW=1` adds **codex, agy, grok** ratings (non-blocking). Authority remains sol + grok.