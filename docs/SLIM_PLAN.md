# Slim plan (2026-12-23, measured at 683c31e)

Goal from the owner: about 50% less code, 20 MB of memory, instant reading.
Status: A and B approved 2026-12-23, on branch `slim/core`. The owner keeps OpenCode and OpenRouter.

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

## Design

- **Storage:** SQLite replaces `ledger.jsonl` in memory. Event ids stay on disk for duplicate removal; hourly rows
  (provider, model, project, speed, cost source) serve every screen; a 60-minute tail serves burn rate.
- **Menu-bar process:** AppKit status item and panel. Holds only the latest numbers. Budget 20 MB, panel open or closed.
- **Refresh helper:** a short-lived process scans logs, writes SQLite and exits, so its memory goes back to macOS.
- **Dashboard and Settings:** a separate process, started on demand and gone when closed.
- **Launch:** show saved numbers first, refresh afterwards.
- **Migration:** import the ledger once, compare totals per provider, day and model, keep `ledger.jsonl` as a backup.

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

## Order

1. A, one feature per commit. 2. Storage and the two-process split. 3. Rest of B. 4. Whatever is chosen from C.
Each step: tests, both review stages, and a memory and timing check with a hard budget.

This goes on its own branch. PR #161 stays as it is: removing the pet from "AI Pet Usage" is not an upstream change.
