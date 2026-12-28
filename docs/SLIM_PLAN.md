# Slim plan (2026-12-23, measured at 683c31e)

Goal from the owner: about 50% less code, 20 MB of memory, instant reading.
Status 2026-12-28: A and B done, in PR #167. C is not decided. Results: [IMPROVEMENT_PLAN.md](IMPROVEMENT_PLAN.md#progress-2026-12-28). The owner keeps OpenCode and OpenRouter.

## Core functions (keep)

1. Current limit % and reset time for Claude, Codex, Grok, Antigravity and Cursor, in the menu bar and panel.
2. Tokens and cost: today, and history by day, project and model.
3. Warnings when a limit is close, used up or reset.
4. Settings: providers on/off, thresholds, launch at login.

## Measurements (this Mac)

| What | Result |
|---|---|
| Installed app, 3 min after start | 588 MB (peak 840 MB) |
| Installed app, settled after about 7 min | 126 MB |
| Live data inside the 588 MB (heap) | about 58 MB |
| App with no data, idle / dashboard open | 22 MB / 34 MB |
| App with a ledger copy, idle / dashboard open | 78 MB / 90 MB |
| Empty AppKit menu-bar app | 12 MB |
| Empty app with the current SwiftUI scene types | 17 MB |
| Prototype panel drawn with AppKit | 16 MB open, first open 16 ms, later 2-6 ms |
| Prototype panel in SwiftUI | 20-21 MB open, first open 44 ms, later 6-25 ms |
| `aipet status` (loads the ledger) | 0.25-0.28 s, 71 MB peak |
| `aipet status --refresh` | 0.5-0.6 s, 132-139 MB peak |
| First index from nothing | 2.2 s, 688 MB peak |
| Prototype SQLite hourly table: 4 dashboard queries | 0.8 ms (24 h), 10 ms (92 days), 1.8 MB process |

The prototypes are simpler than the real panel. Treat their numbers as a floor.

## Design as built

The plan below proposed separate processes for the refresh, the dashboard and an AppKit panel. Measuring showed they are not
needed, so the interface stayed as it was:

- **Storage** (changed on 2026-12-28; the first version kept everything in `usage.sqlite`). That version was never merged into
  `main` or released, and ran on one Mac, without OpenCode. Its data is converted there once with a separate script, checked
  on a copy (every event id and all token totals equal), so the app has no code for it. Released versions use the same
  `ledger.jsonl`, `limits-state.json` and `cumulative-anchors.json` as this one and need no conversion. `ledger.jsonl` is the record of usage. `usage-index.sqlite` is a disposable copy for queries: it holds the events and the scan marks, and limits are in `limits-state.json`. Every total is computed by walking the rows, so the
  numbers are exactly those of the ledger. Events are written, then limits, then marks.
  Delete the index at any time and it is made again from `ledger.jsonl`; the logs are read once from the start, and stored ids prevent double counting. Reading
  the logs from the start announces nothing, so old notifications are not repeated.
- **Scanning:** folders are walked without caching names; logs are read in 1 MB pieces. A change only re-reads that provider.
- **Memory given back:** `MallocSpaceEfficient=1` in Info.plist (`LSEnvironment`). Without it macOS keeps freed scan memory
  charged to the app (measured idle: 31 MB without it, about 20 MB with it and five live providers). It is an undocumented allocator switch; if a macOS version ignores
  it, the app only uses more memory.
- **Launch:** the saved numbers are shown before the first scan.

## Cuts (31,606 production Swift lines; 50% = 15,803)

Estimates. Whole-file counts are measured; edits inside shared files are estimated and earlier audits overshot on those.

### A. Not used on this Mac: about 7,100 lines (22%)

| Part | Lines | Evidence |
|---|---|---|
| Whole pet, both engines | 5,300 | monitor-only mode, pet hidden, pet state unchanged since Nov 15 |
| Claude statusline hook installer | 950 | not in Claude settings, last reading Nov 17; the `/usage` check supplies the limits |
| Diagnostics command, dead code | 500 | command line only, or no caller |
| Claude guess from a token budget | 350 | official reading is used; shows "—" when that expires |

### B. Same screens, less code: about 2,650 lines (8%)

| Part | Lines | Note |
|---|---|---|
| SQLite instead of ledger, canonical checks and Full Reindex | 1,700 | the Full Reindex button goes; it already refuses on this data because old logs are gone |
| Duplicate dashboard sections, separate Limits tab | 500 | exhaustion forecast moves to Today |
| Four near-identical quota checkers into one | 450 | |

### C. Owner's choice: about 3,800 lines (12%)

| Part | Lines | Note |
|---|---|---|
| Desktop widget | 1,750 | installed; use unknown |
| HTML reports and daily export | 700 | daily export is off |
| Colab credits | 600 | currently on |
| Update checker | 500 | |
| Custom fonts and text colours | 250 | default look is in use |

A + B = about 31%. A + B + C = about 43%. Keeping OpenCode and OpenRouter costs about 1,950 lines of the cut.

## Benchmark: before and after (2026-12-28)

`683c31e` (before this plan) against `88ce71f`. Release builds on one Mac, each with its own copy of the same data (about 52,700 usage
records, 483 MB of Claude logs, 437 MB of Codex logs), in a separate home folder with online quota checks off.

| Test | Before | After |
|---|---|---|
| `aipet status`, saved numbers (20 runs) | 259 ms, peak 74 MB | 13 ms, peak 5 MB |
| Refresh with nothing new (10 runs) | 0.29 s, peak 85 MB | 0.05 s, peak 11 MB |
| First run from all logs (3 runs) | 1.88 s, peak 742 MB | 1.87 s, peak 23 MB |
| App memory, peak since launch | 777 MB | 59 MB |
| App memory after 45 s / 5 min / 8 min | 609 / 464 / 205 MB | 17 / 17 / 17 MB |
| Production Swift lines | 30,816 | 20,838 (32% less) |
| App binary / command-line binary | 11.4 / 5.9 MB | 8.9 / 4.7 MB |

- **Goals:** memory is under 20 MB when settled, not at launch or during a refresh. Reading is close to instant. The code is 32% smaller,
  not 50%. The first run is no faster.
- **Same results:** both versions ended with the same number of records. The Codex 5h limit differed (18% before, 19% after): the old version
  went back to an older reading.
- **Limits of the test:** the app ran once per version, for 8 minutes, both at the same time, with the dropdown closed and a log line
  added every 15 s. The old app was still releasing memory when the test ended. The new app ran with `MallocSpaceEfficient=1`, as its
  Info.plist sets.
- **Installed app** (`fde6e0d`, real data, online checks on): 19 MB settled, 47 MB seen just after a refresh, peak 66 MB since launch.

## Order

1. A, one feature per commit. 2. Storage and the two-process split. 3. Rest of B. 4. Whatever is chosen from C.
Each step: tests, both review stages, and a memory and timing check with a hard budget.

This goes on its own branch. PR #161 stays as it is: removing the pet from "AI Pet Usage" is not an upstream change.
