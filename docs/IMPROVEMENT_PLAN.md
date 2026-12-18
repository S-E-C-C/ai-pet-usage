# Improvement plan — accuracy, RAM, OpenBot-aligned UX

**Status:** Draft (2026-12-18)  
**Reviewers:** gpt-6.1-sol (codex), gemini-4-neon-high (agy), grok-4.7 (cursor) — packets in `scratchpad/improvement-plan-packet.md` (local).  
**Related:** [EFFICIENCY_PROGRAM.md](EFFICIENCY_PROGRAM.md), [TRACK-2-ingest.md](TRACK-2-ingest.md)

---

## Executive summary (consensus)

1. **North star:** Release **S1 ≤ 100 MB** `phys_footprint` (Activity Monitor) with monitor-only, dashboard closed, **typical 30-day ledger**, four providers — **and** unchanged usage accounting (ledger, dedup, limits, usagecore-tests).
2. **Honest gap:** the **release** bundle measures ~**483 MB** (2026-12-18, ~12k-event ledger from real provider logs). The earlier ~482 MB "debug, empty ledger" reading was very likely also built from real logs (inferred from the script; that run's JSON was deleted), so the gap is not a debug artifact. 483 MB is a cold-ingest sample, not steady state (corrected 2026-12-18; see `EFFICIENCY_PROGRAM.md`). **≤100 MB** needs **release `.app`**, a **seeded fixture**, and **Track 3** (stop residenting the full 92-day `events[]`). Track 1 + Track 2 fix **lag and spikes**, not the history floor alone.
3. **OpenBot borrow:** **Quota rail** (5h / weekly bars, resets, today total) on a **cheap hot path**; **history** via on-demand analytics / **SQLite rollups** (delta counters), ledger JSONL stays authoritative. **Out of scope:** multi-agent orchestration.
4. **Next 90 days:** **P0** measurement + merge Track 1; **P1** Track 2 ingest; **P2** release RSS attribution + trim rail walks; **P3** rollups + **release** 100 MB gate.
5. **Merge authority:** `SKIP_USAGE_TESTS_RUN=0` full suite; `PRE_COMMIT_REVIEW=1` → **sol + grok `PROCEED`**; efficiency tests that **run**, not compile-only; **S1_BUDGET_MB=100** blocks only on **release** after Track 3 parity (agy/grok/sol agree).

---

## Phased roadmap

| Phase | Window | Goal | Engineering | UX / product | S1 / S2 (release unless noted) | Accuracy risk | Merge blockers |
|-------|--------|------|-------------|--------------|--------------------------------|---------------|----------------|
| **P0** | Weeks 1–2 | Trustworthy measurement; ship Track 1 | S1 JSON: `build_config`, `event_count`, fixture seed; efficiency gate runs tests; baseline release + debug | OpenBot bars shipped; Diagnostics footprint + mode | Record baselines; **no** fail on 100 MB debug | Low | usagecore-tests; `DashboardTodayChromeTests`; sol + grok |
| **P1** | Weeks 3–6 | Track 2 — multi-project lag | `FileListingCache` on Codex/Claude/Grok; `affectedProviders` + periodic full reconcile; debounce max-wait (≈3s) | Monitor-only default for **new** installs; “Resource profile” settings | S2 p95 refresh **&lt;400 ms**; S1 release ~30d **≤160 MB** interim | Medium | + cache/watcher tests; S2 soak when harness exists; sol + grok |
| **P2** | Weeks 7–12 | Release footprint without schema change | Audit `dashboard(todayChrome:false)` walks; profile `internPool` / id set; interim release budget | Copy: charts on demand; monitor-only = low RAM | Seeded release S1 documented; **interim** cap (e.g. no +15 MB regression) | Low–medium | Same tests; `build_config=release` in JSON; sol + grok |
| **P3** | Months 4–12 | Track 3 — rollups | SQLite projection + **hot window** (agy: ~8d in RAM); shadow parity vs ledger; rebuild from JSONL | Cache-read vs billable labels; rollup rebuild in Data Health | **Release S1 ≤100 MB**, S2 ≤120 MB | **High** | Parity suite green; **then** `S1_BUDGET_MB=100`; sol + grok |

*Optional months 7–18 (agy P3): S3 ≤140 MB, S4 best-effort, widget mini-bars, long soak — not 90-day exit criteria (grok).*

---

## P0 detail — measurement contract (sol + grok emphasis)

- Extend `S1FootprintReporter` / `measure-s1-footprint.sh`: `build_config`, binary hash/path, `ledger_events`, persist JSON outside `mktemp` cleanup for CI artifacts.
- Fixtures: **empty** and **synthetic 30-day** (~30k–50k events, 4 providers) inside 92-day retention.
- Add **`Scripts/measure-s2-soak.sh`** (10 writers, p95 refresh ms, peak RSS) — grok/agy; sol: separate append-to-visible latency from debounce.
- Flip efficiency gate default to **`SKIP_USAGE_TESTS_RUN=0`** or add `--filter DashboardTodayChromeTests` (agy) for fast CI.
- **Do not** set `S1_BUDGET_MB=100` on debug SwiftPM in CI.

---

## P1 detail — Track 2 ([TRACK-2-ingest.md](TRACK-2-ingest.md))

- **T2-1:** Listing cache on Codex → Claude → Grok (first PR slice may be **Codex only** — grok).
- **T2-2:** `FileWatcher` → `affectedProviders` + timer full reconcile + manual refresh always full.
- **T2-3:** Max debounce latency + min interval between refreshes under backlog.
- **T2-4:** Rail-only walk-count tests; limits still call same `LimitEngine` semantics (sol: characterization tests for percent parity).

---

## P3 detail — Track 3 (agy sketch + sol gates)

- JSONL ledger: append, dedup, export, reindex unchanged.
- SQLite: dedup index, hourly/daily/project/model rollups; **shadow mode** compares every dashboard total until green.
- Monitor-only: load **hot window + rollups**, not full 92-day `events[]`.
- **Only after parity:** `S1_BUDGET_MB=100` on release blocks merge.

---

## Gates summary

| Gate | When blocking |
|------|----------------|
| `usagecore-tests` (full run) | Every phase |
| `checks/efficiency-gate` (tests execute) | P0+ |
| `PRE_COMMIT_REVIEW=1` (sol + grok) | Every phase |
| `S2` p95 &lt; 400 ms | P1+ (once harness exists) |
| `S1_BUDGET_MB=100` | **P3 release only** |
| `S1_BUDGET_MB=160` (interim) | P1 optional |
| `AIPET_P2_BENCH=1` | Compaction PRs only |

---

## First PR slice (1–2 weeks) — merged reviewer vote

1. **Measurement:** S1 JSON metadata + document debug vs release targets in `EFFICIENCY_PROGRAM.md` (no 100 MB fail on debug).
2. **Track 1 proof:** Efficiency gate runs `DashboardTodayChromeTests`; full suite green.
3. **Track 2 start:** `FileListingCache` on **CodexAdapter** only + quiet second-refresh test (grok); Claude/Grok follow.

**Block:** tests + sol/grok **PROCEED**. **Do not block:** 100 MB.

---

## Panel notes (divergence)

| Topic | sol | agy | grok |
|-------|-----|-----|------|
| 100 MB when | After Track 3 + release + seeded ledger | P2 hot-window SQLite; P3 polish | P3 release only; debug never |
| P1 S1 interim | Regression budget | ≤160 MB release 30d | No regression vs P0 release |
| First ingest step | Adapter caches before routing | Full Track 2 in P1 | Codex-only cache first |
| UX default monitor-only | Recommend | New-install default | S1 mode only in harness until P1 |

---

## References

- OpenBot: [openbot.run](https://openbot.run) — rail vs analytics split.
- Local scripts: `Scripts/measure-s1-footprint.sh`, `checks/precommit-review-gate.sh`, `checks/efficiency-gate/`.

`PLAN_COMPLETE`