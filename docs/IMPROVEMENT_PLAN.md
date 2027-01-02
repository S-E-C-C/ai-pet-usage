# Improvement plan — accuracy, RAM, OpenBot-aligned UX

**Status:** Draft (2026-12-18); latest status in [Progress 2026-12-28](#progress-2026-12-28), which replaces the open list of [2026-12-19](#progress-2026-12-19)  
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
| **P1** | Weeks 3–6 | Track 2 — multi-project lag | `FileListingCache` on Codex/Claude/Grok; `affectedProviders` + periodic full reconcile (both deferred 2026-12-19, see Progress); debounce max-wait (≈3s) | Monitor-only default for **new** installs; “Resource profile” settings | S2 p95 refresh **&lt;400 ms**; S1 release ~30d **≤160 MB** interim | Medium | + cache/watcher tests; S2 soak when harness exists; sol + grok |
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
- **T2-2:** (deferred 2026-12-19 on the profiling recommendation, see Progress) `FileWatcher` → `affectedProviders` + timer full reconcile + manual refresh always full.
- **T2-3:** Max debounce latency + min interval between refreshes under backlog.
- **T2-4:** (walk-count half deprioritized 2026-12-19; parity half not started, see Progress) Rail-only walk-count tests; limits still call same `LimitEngine` semantics (sol: characterization tests for percent parity).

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

## Progress (2026-12-19)

All commits below are on `local/integration` and in upstream PR #161 (which now also replaces #144, #152, #153, #159 and #165). Each was committed after stage 1 (sol + grok) and stage 2 (sol + Fable) returned PROCEED; the messages of all but 1192ba2 and bb07fac record it; those two are recorded in the working-session logs only.

| Plan item | Status | Commit | Result |
|-----------|--------|--------|--------|
| P0 Track 1 (Today-chrome split, monotonic append, widget test isolation) | Done | 5369e19 | Efficiency gate runs the suite and fails if a contract test is missing |
| First PR slice 1: S1 JSON metadata | Done | 7c32202 | `measure-s1-footprint.sh` had always fallen back to a debug build (wrong binary name); now records `build_config`, binary hash, ledger lines, `fixture_seed`. Release baseline ~483 MB, ~12k-event ledger (cold ingest) |
| First PR slice 3 / T2-1: listing cache on Codex | Done | 7c32202 | Quiet second refresh does not re-walk; parity with the uncached scanner |
| T2-1: listing cache on Claude Code and Grok | Done | 7c1c1f2 | `ClaudeGrokListingCacheTests`: quiet-refresh and parity sequences; red-checked against uncached adapters |
| T2-2: `affectedProviders` routing | **Deferred 2026-12-19** (profiling recommendation; not built) | — | The refresh profile below puts all adapters at ~33 ms, so routing could save ≤33 ms per refresh; skipping providers risks the quality-note / freshness contract |
| T2-3: debounce max-wait + min refresh interval | Not started | — | — |
| T2-4: rail-only walk-count tests | Deprioritized | — | Measured: the dashboard build they would guard is ~2 ms of a refresh |
| T2-4: `LimitEngine` percent-parity characterization tests (sol) | Not started | — | No rail-only vs full-path parity test exists. Existing `Limit49CharacterizationTests` (`Limit49Tests.swift`, last changed in e1e221b) pin `LimitEngine` replay/idempotence, and 1192ba2's `GrokIdleRefreshTests` pin Grok idle re-read behaviour (the new `fold` branch, the cases that must still fold, and no state-file rewrite); neither compares the two paths |
| Grok idle limit re-read (found by profiling) | Done | 1192ba2 | Idle refresh no longer rewrites `limits-state.json` / `scan-state.json`. Profile run (copy of real data): quiet refresh ≈62 → ≈30 ms. Separate before/after proof, also on a copy of real data (in-process wall clock, 10 refreshes, the 9 with no new data × 2 files): rewrites 18/18 → 0/18, refresh time 70–78 → 34–41 ms |
| UX: OpenBot quota rail in the menu | Done | 5369e19 (bars), d96eb93, cc1be44, 970ef17, b9f8c82, f58d2b8 | Bars fill the row; weekly/monthly reset day; 5h countdown; pace marker; gauge fill green → blue (also in the dashboard gauges and the pet panel) |
| Build: plain `swiftpm.sh build -c release` | Fixed | bb07fac | UsageCore gets `-enable-testing` in release (owner-accepted: binary ~2.7% larger) |

**Refresh profile** (release, a copy of the app's real ~47k-event ledger — a different data set from the ~12k-event S1 baseline; before 1192ba2): quiet refresh ≈62 ms = load state 12.5, adapters 33 (Antigravity scan 20, Grok scan + ingest 9.5), scan-state write 14.5, dashboard 2. 1192ba2 removes the scan-state write and the limits commit and reconcile-generation bump behind it. No post-fix breakdown was recorded, so how the remaining ~17.5 ms of the ≈62 → ≈30 ms drop splits across load state and the Grok path is not measured.

**Accepted trade-off (1192ba2, owner):** Grok's stored `observedAt` stays at the last billing-line change. A reading stamped before a skipped refresh now applies instead of being inert (needs a backwards clock step for Grok), and "last data" / diagnostic data age show the last change rather than the last refresh.

**Open:**

- Largest remaining refresh cost: Antigravity scan (~20 ms, pre-1192ba2 profile).
- `measure-s1-footprint.sh`: a failed `mkdir` of the output dir, a missing binary, or no footprint JSON exit 1, the same code as "over budget" (an unwritable output file already exits 2); fix before CI enables `S1_BUDGET_MB`.
- Listing cache follow-ups: non-local roots and UF_HIDDEN trees pay the walk plus the fallback every refresh; the lock is held for the whole walk; missing tests for hiding a file after a cache hit (the covered UF_HIDDEN step hides it before), truncating a file in place (the covered step replaces it), renaming a project dir, recreating a Grok session dir (from the 7c1c1f2 review).
- Stage-1 grok can open with a preamble line, which the first-line parser counts as FIX; re-run when that happens (session logs).
- Menu: when Grok reports >100%, the warning icon shifts that row's percentage (~15 pt, reported by the menu session, not re-measured).
- P0 still open: `Scripts/measure-s2-soak.sh` does not exist; S1 has no seeded fixture yet (`fixture_seed` is null).

---

## Progress (2026-12-28)

The memory goal of this plan is met. The way there was [SLIM_PLAN.md](SLIM_PLAN.md) (features removed, usage read from disk) instead of rollups and a hot window. Everything is on branch `slim/core` at 3f970ee and in upstream PR #167, which replaced #161.

| Goal | Before | Now |
|------|--------|-----|
| Release app settled, dashboard closed, target ≤100 MB | 126 MB (683c31e) | 17–21 MB with about 52,600 real events and five providers |
| Highest memory at start | 777–840 MB (683c31e) | 59–66 MB |
| Just after a refresh | not measured | 35 MB and 47 MB (one reading each); the second was back at 19 MB within about 25 s |
| `aipet status` from stored data | 0.26 s | 0.013 s |
| First run from all logs (`aipet`) | 1.88 s, peak 742 MB | 1.87 s, peak 23 MB (no faster) |
| Swift lines in `Sources` without tests | 30,816 (683c31e) | 20,891 (−32%; 20,838 at 88ce71f) |

Measured on one Mac by hand, not with the S1 script or a seeded fixture. A side-by-side benchmark of 683c31e and 88ce71f on the same data, with its limits, is in [SLIM_PLAN.md](SLIM_PLAN.md#benchmark-before-and-after-2026-12-28). Growth check with the command-line tool on copies: a normal refresh peaks at 9 MB, and at 10 MB with ten times the data. The daily clean-up peaks at 15 MB and 19 MB.

**Done on 2026-12-28**

- **Storage (88ce71f):** `ledger.jsonl` is the main record again, as the upstream owner asked. `usage-index.sqlite` is a copy for queries that is rebuilt when it is missing, damaged or out of date. This keeps the plan's rule that the JSONL ledger stays authoritative.
- **Clean-up:** usage older than 92 days is removed from the ledger and the index, at most once a day.
- **Review of 88ce71f:** stage 1 (sol + grok) returned PROCEED on the seventh run. Real findings were reproduced by a failing test first. 885 tests pass. As the owner decided, this commit had no other second stage.
- **Fable use and reset date (fde6e0d):** when `claude /usage` gives no Fable limit, the Claude Code card shows Fable tokens and estimated cost for the last 7 days. A weekly reset date printed with a year is now read; before, it was left blank. 886 tests pass; an independent review, then sol + grok, returned PROCEED.
- **Installed** on this Mac: 88ce71f, then fde6e0d. The reset date was confirmed in the installed app; the Fable row was only checked in a rendered image. With 88ce71f, all 48,386 earlier records were kept and 4,238 were converted from the SQLite-only version, with equal token totals. Old data files were deleted; backups are kept.
- **PR #167:** pushed, title and description rewritten, conflict with `main` gone. The description now has the benchmark and the fde6e0d changes. Its two workflows still wait for a maintainer's approval, so there is no CI result yet.

**Plan items that changed since 2026-12-19**

| Plan item | Status | Note |
|-----------|--------|------|
| T2-1: listing cache | Removed | Folders are walked without a cache since 98e5ef7, so the listing cache follow-ups are obsolete |
| T2-2: `affectedProviders` routing | Done | A changed log only re-reads its own provider (98e5ef7) |
| P3: SQLite rollups, hot window, shadow parity | Replaced | Totals are computed by walking the rows of the index, so there are no rollups to keep equal |
| Scan-state write per refresh | Gone | Scan marks are in the index |
| Stage-1 verdict parser | Changed | Fails closed since 1313dd9. A preamble with the word "FIX" still blocks an approval; run the gate again |

**Open**

- PR #167: maintainer's approval of the workflows, the decision on the removed features, and the check of the Claude Fable 5.2 price. We suggested merging it before #169, whose test gate would otherwise block it.
- SLIM_PLAN group C (widget, HTML reports, Colab, update checker, fonts and colours): not decided. The 50% code goal is not reached without more cuts.
- T2-3: debounce max-wait and minimum refresh interval. Not started.
- T2-4: `LimitEngine` percent-parity tests. Not started.
- P0: no `Scripts/measure-s2-soak.sh` and no seeded S1 fixture. In `measure-s1-footprint.sh`, a missing binary still exits 1, the same code as "over budget". `S1_BUDGET_MB=100` is therefore not a CI gate yet.
- Memory of the installed app over a normal day, and with the dashboard open, has not been measured. The installed fde6e0d was only watched for the first minutes: 19 MB settled, peak 66 MB.
- Fable row: look at it once in the installed app.

## Progress (2026-12-31)

`main` gained #169 (a required-test gate for `usagecore-tests`), #171 (Codex limits helper containment) and #172 (a Claude message counted once when its log lines repeat). `slim/core` is now at 594eb99 and up to date with `main`.

**Done on 2026-12-31**

- **Merge of `main` (0590a4e):** conflicts resolved. Files deleted on this branch stay deleted, #171's stricter helper checks replace the branch's copies, and the #172 tests were rewritten for the branch's adapter, which already counts the first line of a repeated message. Skips that remain throw `XCTSkip`; #169's policy, workflow self-test list and skip table follow the deleted files. The commit gate's review saw `main`'s new gate code as new and sol asked for fixes in it, so the merge was committed on the owner's go. Then sol + grok reviewed only the merge's own changes (`git show --remerge-diff`) and both returned PROCEED. Their one finding, a wrong suite name in `VERIFICATION-GATE.md`, is fixed in 594eb99 (gate green, sol + grok PROCEED).
- **Refresh interval (23acd3c):** ported from upstream #174. A saved interval outside 15–300 s (including NaN, infinity and 1e19) used to end the app; it is now held to the slider's range when read, and 45 s replaces a non-number. A source check makes sure the app reads it only through that limit. Gate green, sol + grok PROCEED. #174's pet-size part does not apply, since the pet is removed.
- **#169's gate (upstream #175, branch `fix/aipet-gate-bounds`, f14f4ca):** of sol's three findings in it, only one reproduced: evidence files were read in full before their size check (a 100 MiB file, 100 MiB peak). They are now read up to 64 MiB, and the policy may not set a limit above that. The gate's own suite has 109 tests passing; sol + grok PROCEED in round 2. The other two did not reproduce: a timed-out build returns at the timeout on Python 3.9, and the document's `FAIL` for an unregistered test matches the code.
- **PR #167:** 0590a4e, 23acd3c and 594eb99 pushed. The description now covers them, the 903 tests, and what #169's check will say.

**Open**

- PR #167: #169's check will not accept it as it stands. It changes protected files (`Package.swift`, `Scripts/swiftpm.sh`, `TestHarness.swift`, two under `.github/`) and unregisters 443 of `main`'s 919 tests. That is the owner's decision, together with the removed features and the Claude Fable 5.2 price. The earlier suggestion to merge it before #169 no longer applies.
- PR #175: the gate change touches a protected path, so it needs the owner's own review.
- Upstream #173 (owner's draft: invalid token counts and amounts kept visible) is open and not ported.
- 0590a4e and 23acd3c are built and tested, not installed.
- Unchanged from 2026-12-28: SLIM_PLAN group C, T2-3, T2-4, the P0 scripts, a day-long memory reading, and the Fable row in the installed app.

## Progress (2027-01-01)

Covers the commits after 594eb99, from the evening of 2026-12-31 to 2027-01-01. `slim/core` is at 46209b6, pushed to PR #167. The PR description covers everything up to 2c4701d; the later commits change no code. Every code commit below passed the commit gate (sol + grok PROCEED).

**Done**

- **Theme fixes for #163 (dce6765, cc8ab15, 541005b):** warning and danger colours on the menu-bar badge now win under every badge ink. A font or text-colour change redraws in place through an observable theme store, keeping the open tab, the selected project and the scroll position. Text colours and badge ink that fail contrast, or sit too close to the warning colours, fall back to the system colour. Dashboard text has a 9 pt floor.
- **Widget and "today" for #164 (cc8ab15, 541005b, f5ef0f8):** the widget no longer shows "$0.00" or "0 tokens today" when prices or data are missing. "Today" is now the local calendar day on every surface, the widget included. This replaces the owner decision of 2026-12-20 to keep UTC. `aipet usage --json` moves to schema 2 with `date_local`. f5ef0f8 fixes the widget build that 541005b broke; the widget now refreshes at local midnight.
- **#57, #69, #51 (cc8ab15):** cost captions say how much of the unpriced tokens are cache reads. `Scripts/test-price-gates.py` tests the pricing gates in the pricing workflow. #51 has an ADR on what the JSONL ledger cannot tell apart.
- **Grok weekly % (4755bb5, then 2c4701d):** 4755bb5 removed the Grok % as "credit usage". On 2027-01-01 the owner confirmed that `creditUsagePercent` is the weekly limit shown by the Grok CLI's `/usage` (live 73%), so 2c4701d reverts 4755bb5:
  - Grok has only a weekly quota, so any 5-hour % is blanked on every surface.
  - The local log and the opt-in network check share one reset rule. Every end date given (`billingPeriodEnd`, `currentPeriod.end`) must be a readable future date, a % with no reset date is not shown, and the earlier date is the reset.
  - The newest billing line decides: a missing %, a malformed field or a `null` config gives no %, and an older line never stands in.
  - A % above 100 shows as 100% with a warning mark, from either source.
  - The log % keeps high/stale confidence. Marking it estimated would show "Awaiting fresh provider reading" on the dashboard and CLI.
  - The commit gate's Grok notes were corrected to the owner's decision.
  - It passed the gate in round 9; each reproduced finding was fixed with a test that failed first. 922 tests.
- **Merge of upstream main (46209b6):** #167 conflicted with upstream `main` only because of 397f6fe (#174), which 23acd3c had already ported without the pet-size part. Every conflict was resolved to `slim/core`; `AppSettings.swift` and `main.swift` would have gained a second refresh setting and a second test list, so both were kept as they were too. The merged tree is identical to 5131f64, so the commit gate had nothing to review and refused the empty packet; the owner approved the commit without it. The pre-commit hook passed and the suite stayed at 80509 assertions. GitHub now reports #167 as mergeable but still blocked; which rule blocks it was not checked.
- **Issue triage:** #58 (`aipet reindex --provider`), #59 (receipts for reindex, compact and slice-replace) and #151 (ownership proof for stale statusline hooks) no longer apply to `slim/core`: 98e5ef7 removed reindex and slice-replace, compact no longer exists as a separate step, and c2ae071 removed `aipet install-hook`. The only remaining rewrite of `ledger.jsonl` is the automatic daily retention removal, which has no GUI or CLI entry point. A closing proposal is posted on each; closing needs a maintainer, because the fork account cannot close upstream issues.
- **Installed:** the 2c4701d build is in /Applications. That build includes 0590a4e and 23acd3c. The owner confirmed that Grok usage shows again. Right after the relaunch the app saved Grok weekly 75% in `widget-snapshot.json`.

**Open**

- Grok: a cached network reading can win over a newer log reading, and when the opt-in check is on, the menu labels the % "estimated". Both are known and were left out of 2c4701d. When Grok reports more than 100%, the warning icon shifts that row's percentage.
- Not checked in the running app: the theme redraw and scroll behaviour (dce6765, cc8ab15, 541005b) and the widget changes.
- #163, #164, #57, #69, #51 and #79 stay open upstream until #167 is merged. #149 waits for a maintainer to close it. #109 waits for the owner to reproduce it with the probe build. #58, #59 and #151 wait for a maintainer to close them. No open issue needs code. Not checked: people who installed the statusline hook with an older version may still have it in Claude's settings after moving to #167.
- Unchanged: #169's check will not accept #167 as it stands; the owner's review of #175; SLIM_PLAN group C; T2-3; T2-4; the P0 scripts; a day-long memory reading; the Fable row in the installed app.

---

## References

- OpenBot: [openbot.run](https://openbot.run) — rail vs analytics split.
- Local scripts: `Scripts/measure-s1-footprint.sh`, `checks/precommit-review-gate.sh`, `checks/efficiency-gate/`.
- T3/Herdr borrow plan (L0–L2): [T3_HERDR_LEARNINGS_PLAN.md](T3_HERDR_LEARNINGS_PLAN.md).

`PLAN_COMPLETE`