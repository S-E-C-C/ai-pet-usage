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
  S1_BUDGET_MB=100 bash Scripts/measure-s1-footprint.sh   # exit 1 if over budget
  ```
  Requires a built `dist/AI Pet Usage.app` or SwiftPM `AIPetUsage`. Sets `AIPET_DATA_DIR` to a temp tree (monitor-only settings), writes JSON with `phys_footprint_mb`.
- Pre-commit: `PRE_COMMIT_REVIEW=1 bash checks/precommit-review-gate.sh` — **gpt-6.1-sol** + **grok-4.7** authority.

**Track 2 backlog:** `docs/TRACK-2-ingest.md`

## Panel reviews (design / PR packets)

For efficiency PRs, optional `PANEL_REVIEW=1` adds **codex, agy, grok** ratings (non-blocking). Authority remains sol + grok.