# Track 2 — Ingest path efficiency (engineering ticket)

**Goal:** Cut FSEvents refresh **CPU** and transient **RAM** when many projects write logs, without changing ledger semantics (100% usage accuracy).

**Depends on:** Track 1 (`todayChrome`, lazy dashboard tabs, monotonic append) merged.

## Problem

Each `refresh()` still:

1. Lists **all** JSONL files for **Codex, Claude Code, Grok** (`JSONLScanner.listFiles` every time).
2. Scans **every enabled provider**, even when FSEvents implicated one root.
3. Rebuilds menu-bar `dashboard()` walks (mitigated by Track 1 when dashboard closed / not on Today).

`FileListingCache` exists only on **Cursor** and **Agy** adapters.

## Deliverables

| ID | Task | Acceptance |
|----|------|------------|
| T2-1 | Port `FileListingCache` to `CodexAdapter`, `ClaudeCodeAdapter`, `GrokCodeAdapter` | Adapter tests: second refresh with unchanged dirs → `fullWalks` unchanged; fixture dirs with mtime churn → miss only touched roots |
| T2-2 | Plumb **changed path hints** from `FileWatcher` through `AppModel.refreshNow` into `UsageCoordinator.refresh(affectedProviders:)` | Full reconcile every N minutes or on manual refresh; no missed events in `ProcessSafetyTests` / monotonic matrix |
| T2-3 | Coalesce FSEvents: max debounce cap (e.g. 3s) + min interval between full refreshes when backlog | Stress fixture: p95 refresh &lt; 400ms at S2 synthetic load |
| T2-4 | `dashboard()` **rail path**: limits + today total only when `!todayChrome` (already partial) — audit remaining walks (`limitState` / `fiveHourBlock`) for lazy official paths | `DashboardTodayChromeTests` + new walk-count test for rail-only assembly |

## Measurement

- **S1:** `bash Scripts/measure-s1-footprint.sh` (idle RSS, monitor-only).
- **S2 (synthetic):** script TBD — concurrent log append harness + `measure-s1-footprint.sh` with `AIPET_S1_SETTLE_SEC` after soak.
- Gate (optional CI): `S1_BUDGET_MB=100 bash Scripts/measure-s1-footprint.sh`.

## Out of scope (Track 3)

- SQLite rollups replacing in-memory `events[]` for analytics queries.
- Widget mini progress bars (UI only).

## References

- `docs/EFFICIENCY_PROGRAM.md`
- OpenBot: separate quota rail vs analytics DB (`nightly-labs/openbot` analytics.md)