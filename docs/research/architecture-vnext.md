# AI Pet Usage — Architecture VNext: Building a Secure, Lightweight and Scalable Foundation

> **Status: research report.** This document summarizes completed architecture research and the evidence behind it. It is not an architecture decision record. No storage, user-interface or migration candidate described here has been implemented or accepted, and the report makes no delivery commitments.
>
> **Source revision.** Unless stated otherwise, statements about the current code refer to commit [`a22c2cc`][rev], the `main` branch when this report was written (December 2026). Later revisions may differ. Historical measurements are reported with the date and build they were taken on.

## Contents

- [How to read this report](#how-to-read-this-report)
- [1. Executive summary](#1-executive-summary)
- [2. Current architecture](#2-current-architecture)
- [3. Resource-efficiency findings](#3-resource-efficiency-findings)
- [4. Architecture alternatives](#4-architecture-alternatives)
- [5. Storage](#5-storage)
- [6. Security and resource-safety principles](#6-security-and-resource-safety-principles)
- [7. Lessons from the Selective Architectural Rebuild research](#7-lessons-from-the-selective-architectural-rebuild-research)
- [8. Scalability strategy and budgets](#8-scalability-strategy-and-budgets)
- [9. Continuous verification](#9-continuous-verification)
- [10. Preferred direction](#10-preferred-direction)
- [11. Feasibility roadmap](#11-feasibility-roadmap)
- [12. Methodology and limitations](#12-methodology-and-limitations)
- [References](#references)

## How to read this report

Claims are labeled by the kind of evidence behind them:

| Label | Meaning |
|---|---|
| **Source** | Confirmed by reading the repository source at the pinned revision. |
| **Measured (historical)** | Measured before this research, on the date and build stated. Not re-measured for this report. |
| **External** | Stated in first-party external documentation or upstream source code, as cited. |
| **Inference** | Reasoned from the evidence above. Not directly measured. |
| **Hypothesis** | Plausible but unverified. Requires an experiment. |
| **Proposed** | A proposed experiment or change. Not implemented. |

## 1. Executive summary

AI Pet Usage is a local-first macOS menu-bar application. It reads usage records that AI coding tools write on the local machine, keeps a canonical local ledger of usage events, and shows token usage, cost estimates and limits in the menu bar and in a dashboard window.

A menu-bar utility stays resident for the whole working day. Its idle memory, CPU wake-ups and energy use are paid continuously, including the many hours when nobody is looking at it. Resource efficiency is therefore a product requirement, not a late optimization. Memory safety, data integrity, privacy and scalability are treated as mandatory properties: an architecture that reduced footprint at the expense of any of them would not be acceptable.

This research evaluated whether, and where, the architecture should change, rather than assuming that a rewrite is needed. The main findings are:

- **The largest known memory costs are structural, not language- or framework-level.** The current design keeps the entire retained usage history in process memory and, historically, processed the whole ledger file in memory during compaction. With a real ledger of about 98 MB, transient peaks reached about 1.3 GB before a targeted fix and about 0.66 GB after it, while the median footprint stayed around 150–160 MB *(Measured, historical; §3)*.
- **No measurement shows that SwiftUI is the primary memory cost.** The idle cost of the presentation framework has not been isolated; it remains an open experiment.
- **Changing language or GUI toolkit would not, by itself, remove the measured costs.** A rewrite that still loaded the whole history into memory would keep the same scaling behavior.

The preferred direction is:

> **Native Swift + Bounded Resource Architecture + Single Canonical Authority + Demand-driven UI + Continuous Verification.**

For storage, the preferred candidate keeps an append-only journal as the single canonical authority and adds a rebuildable SQLite projection for bounded, indexed queries (**A1-J** in this report). Making SQLite itself the canonical store (**A1-S**) remains a conditional candidate that needs additional feasibility evidence. Both are candidates only. The next step is executable feasibility work and baseline measurement, not migration (§11).

## 2. Current architecture

Statements in this section are *Source* at [`a22c2cc`][rev] unless marked otherwise.

### 2.1 Language, toolchain and dependencies

- The project is a Swift package with no third-party package dependencies ([`Package.swift`][pkg]). The minimum deployment target is macOS 14 ([L10][pkg-platform]).
- The manifest uses Swift tools version 6.0 but compiles every target in the Swift 5 language mode (`-swift-version 5`) ([L1–6][pkg-swift5]). The compile-time data-race checking of the Swift 6 language mode is therefore not enabled ([Swift 6 announcement][swift6]).
- The system SQLite library is already linked, for one purpose: opening another tool's local database read-only ([`OpenCodeAdapter.swift` L452][src-opencode-sqlite]).

### 2.2 Modules

| Module | Role | Swift source at `a22c2cc` |
|---|---|---|
| `UsageCore` | Library: provider adapters, canonical ledger, pricing, limit engine and refresh coordination. No UI dependencies. | 33 files, ~12,600 lines |
| `PetCore` | Pet behavior, mood, pixel-art animation and appearance logic used by the app. | 21 files, ~3,600 lines |
| `AIPetUsage` | The macOS application: SwiftUI scenes and AppKit integration. | 19 files, ~6,500 lines |
| `aipet` | Command-line tool built on `UsageCore` and `PetCore`. | 2 files, ~500 lines |
| `usagecore-tests` | Executable test runner and fixtures. | 42 files, ~22,300 lines |

### 2.3 Application shell

- The app declares a SwiftUI `MenuBarExtra` in window style, a `Window` for the dashboard and a `Settings` scene ([`AIPetUsageApp.swift` L17–39][src-app-scenes]). It runs with the `.accessory` activation policy, so it has no Dock icon ([L47][src-app-policy]).
- The floating pet uses AppKit panels (`NSPanel`) ([`PetPanel.swift`][src-petpanel]).
- `AppModel` is a main-actor `@Observable` model that owns refresh scheduling and UI state ([`AppModel.swift` L10–12][src-appmodel]).

### 2.4 Canonical accounting and persistence

- **Provider adapters.** Usage data enters through provider adapters. An adapter reads one tool's local log files and turns them into normalized usage events and, where the tool provides them, rate-limit readings. Each adapter declares the local directories it reads, which the file watcher also uses, and resumes from recorded read positions on each refresh ([`Models.swift` L603–626][src-adapter-protocol]; [`docs/ADAPTER_CONTRACT.md`](../ADAPTER_CONTRACT.md)).
- **Event model.** A canonical usage event holds identifiers, a timestamp, token counts, model and project attribution, source information and cost fields ([`Models.swift` L61–102][src-models]).
- **Ledger.** `UsageLedger` stores events in an append-only JSON Lines file, `ledger.jsonl` ([`UsageLedger.swift`][src-ledger]; see also [`docs/DATA_SOURCES.md`](../DATA_SOURCES.md)).
- **Retention.** The default retention is 92 days ([`LimitEngine.swift` L31][src-retention]). Expired records are removed by compaction, which runs when at least 64 records have expired or the oldest expired record has been expired for at least an hour ([`UsageLedger.swift` L578–588][src-compact-trigger]). Between compactions, expired lines can remain in the file, but product logic sees only events inside the retained window ([`UsageLedger.swift` L873–890][src-retained-view]).
- **Raw-record preservation.** Compaction is raw-preserving: retained lines are kept byte for byte rather than re-encoded from a typed model. A versioned canonicalizer validates the file first, and compaction is skipped if the file cannot be verified ([`CanonicalLedger.swift` L3–40][src-canon-spec]; [`UsageCoordinator.swift` L854–870][src-compaction]).
- **Durability.** File data is synced with `F_FULLFSYNC`. Any failure is treated as a failed mutation and is never downgraded to a plain `fsync` ([`UsageLedger.swift` L23–39][src-durability-ops], [L728–734][src-fullfsync-fail]). After a rename, the containing directory is synced with `fsync`; if that sync fails, the outcome is treated as unknown. The code neither acknowledges nor rolls back the change, and it reconciles with the on-disk state on the next load ([L754–760][src-unknown-outcome]). The source treats a successful `F_FULLFSYNC` as its commit boundary and does not claim an absolute guarantee against power loss ([L23–27][src-durability-comment]).
- **Cross-process coordination.** The app and the command-line tool share one data directory and serialize write phases with an advisory `flock` lock ([`Persistence.swift` L87–91][src-flock]). A file fingerprint (device, inode, size and modification time) acts as a compare-and-swap guard against concurrent rewrites ([`UsageLedger.swift` L590–595][src-fingerprint]).
- **In-memory state.** On load, the ledger reads the entire file, splits it into lines, decodes every record and sorts the result ([`UsageLedger.swift` L146–214][src-ledger-load]). The process then keeps the full event array, the set of event IDs, sets of reserved and raw-only record identifiers, and a string intern pool in memory ([L44–65][src-ledger-state]). Appending events re-sorts the array ([L297][src-append-sort]).

### 2.5 Background refresh and presentation

- After an initial refresh, the app watches provider log directories with FSEvents and also runs a fallback loop. The loop sleeps 300 seconds when all enabled provider directories are watched, and otherwise uses the configured refresh interval, with a minimum of 15 seconds ([`AppModel.swift` L116–130][src-refresh-loop]). File changes trigger a refresh after a one-second debounce ([L134–143][src-watch]).
- Every loop iteration re-plans the watched directories and restarts file watching ([L127][src-refresh-restart]). Starting the watcher always stops and invalidates the previous FSEvents stream before creating a new one ([`FileWatcher.swift` L37–69][src-filewatcher]).
- Every refresh computes a full `DashboardState`, including today's totals, limit states and per-provider summaries, whether or not the dashboard window is open ([`UsageCoordinator.swift` L1322–1324][src-refresh-return], [L1329–1336][src-dashboard-state], [L1347–1350][src-dashboard-limits]). Much of this data also drives the menu bar, the pet and alerts, so separating what must stay current from what can be computed on demand is part of the proposed work (§11).
- Page-level aggregations are cached by ledger revision, pricing revision and date range ([`UsageCoordinator.swift` L230–239][src-caches]). Closing the dashboard window only clears an "open" flag, so page data and caches are retained ([`AppModel.swift` L263–275][src-dashboard-close]).
- Monitor-only mode destroys the pet panel and its interaction engine instead of hiding them ([`AppModel.swift` L461–478][src-monitor-only]). This is an existing example of releasing resources rather than hiding them.
- A SwiftUI retention pattern, in which tab-item records accumulated while the dashboard window was open, was found and fixed by isolating observation in subviews ([`DashboardViews.swift` L93–100][src-tabview-fix]). It shows that framework-level retention can occur and needs testing. It does not establish SwiftUI as the dominant memory cost.

### 2.6 Verification infrastructure

- `usagecore-tests` is an executable target with a small custom harness. A run ends with `PASS — N assertions` and exit status 0, or with `FAIL` and exit status 1 ([`TestHarness.swift` L57–79][src-harness]).
- Suites are registered by hand; there is no automatic test discovery ([`main.swift` L9][src-main-reg]). At `a22c2cc` the runner registers 103 suites. A suite that is written but not registered does not run, and nothing reports its absence.
- Alternate execution modes, such as an environment-gated benchmark mode, bypass the normal suite entirely ([`main.swift` L3–7][src-main-bench]).
- The ledger's file-system operations are injectable, and existing durability tests use this seam to simulate failures ([`UsageLedger.swift` L23–39][src-durability-ops]; [`DurabilityTests.swift` L29–48][src-durability-tests]).
- Every pull request runs the `swift-tests` job on macOS 15: build, the test runner, release-tooling tests and signing-pipeline tests ([`swift-tests.yml` L31–50][src-ci]). Other workflows validate pricing data and the status-line hook when the relevant files change.

## 3. Resource-efficiency findings

Architecture VNext did not run new performance measurements. Figures in this section come from earlier memory investigations, or are inferences from them. They describe one machine and one real, long-running ledger, and they should not be read as general guarantees.

### 3.1 Separating resource categories

"Memory use" covers several things with different causes and different fixes:

| Category | In the current design | Scales with | Evidence |
|---|---|---|---|
| Retained canonical state | The full in-memory event array, ID sets and interned strings for the retained history | Retained event count | Source; Measured (historical) |
| Temporary parsing allocations | Whole-file read, line splitting and decoding at load time | Ledger file size | Source |
| Compaction working memory | Whole-file read, validation and raw-preserving rewrite when expired records are removed | Ledger file size, on every compaction | Source; Measured (historical) |
| Query working memory | Aggregations over retained events for dashboard pages, trends and limits, cached by revision and range | Events in the queried range; number of cached pages | Source |
| Presentation memory | SwiftUI and AppKit view state, images and windows; the pet panel when enabled | UI surfaces in use; not inherently proportional to history | Source; not separately measured |
| Background CPU and energy | Refresh cycles, FSEvents stream restarts, polling and snapshot recomputation | Refresh frequency × work per refresh | Source; not measured |

Retained state determines the settled footprint. Parsing and compaction memory determine transient peaks. Presentation memory and background work determine what the user pays while the app simply sits in the menu bar. Each needs its own measurement; a single "RAM" number mixes them together.

### 3.2 Full-history residency

Because the ledger keeps every retained event in memory, the settled footprint grows with the retained history. Two historical observations bound the cost per event:

- A heap analysis in September 2026 (about 140,000 events, 71 MB ledger) found the event array alone to be a single allocation of about 53 MB, roughly 0.4 KB per event before strings and ID sets are counted *(Measured, historical)*.
- In October 2026, the median whole-process footprint was about 150–160 MB with roughly 186,000 retained events. That is at most about 0.9 KB per event, an upper bound that also includes the application's fixed overhead *(Measured, historical)*.

Extrapolating linearly, the current design would need roughly 0.4–0.9 GB of retained memory at one million retained events, the Heavy profile in §8 *(Inference)*. The retention window limits this for typical users, but the structure itself provides no bound: memory follows whatever volume the user's tools produce within the retention period.

Streaming the file through memory is not enough to fix this. While the complete event array or full-history ID structures remain resident, the design cannot be described as having bounded memory.

### 3.3 Historical memory investigation and the compaction fix

**Environment** *(Measured, historical)*. One Apple silicon Mac; locally built release-configuration app bundles; a real ledger of about 98 MB (about 94 MiB; roughly 186,000 events; contents not published); pet display off; two continuous five-hour observation windows. The primary metric was the macOS physical footprint (`phys_footprint`) in megabytes as reported by system tooling. Resident set size (RSS) was recorded separately and not used as a proxy. Peaks come from periodic samples and from the kernel's lifetime high-water mark (`phys_footprint_peak`), which does not depend on sampling frequency.

**Root cause.** The investigation found that each compaction parsed the whole ledger more than once and created a whole-file string copy, although each compaction removed only about 32–48 KB, roughly 0.03–0.05% of the file. The fix (commit [`4ab7fe7`][fix-commit]) changed the compaction guard to a validate-only pass that does not keep the canonicalized output, and released temporary objects promptly.

| Five-hour window | Before fix (15 Oct 2026) | After fix (17 Oct 2026) | Change |
|---|---:|---:|---:|
| Median footprint, whole run | 162 MB | 153 MB | about −6% |
| Median footprint, settled | 161 MB | 153 MB | about −5% |
| Lifetime peak (kernel high-water mark) | 1,336 MB | 660 MB | about −51% |
| Largest sampled footprint | 1,127 MB | 660 MB | about −41% |
| Compactions observed | 13 | 10 | similar frequency |

The two runs sampled at different intervals (about once a minute before, every five seconds after), so the kernel high-water mark is the most robust comparison. "Settled" excluded the first 15 minutes in the earlier run and the 30 seconds around each compaction in the later run, so the two settled medians are only approximately comparable. The builds also differed in other respects, and the earlier build was not pinned to an exact source revision. In both runs the footprint returned to its settled level within minutes after each compaction, and neither run showed sustained growth.

**Interpretation.**

- The fix roughly halved the worst transient peak. It did not materially change the median footprint, which is dominated by retained state.
- Compaction frequency did not change. On an active ledger it still ran every 20–30 minutes, and every run still read and rewrote the entire file to remove a tiny fraction of it.
- What remains: full-history residency (§3.2); compaction I/O and memory proportional to file size; and startup work proportional to file size (the startup peak in the post-fix run was about 323 MB).

### 3.4 What the evidence does not show

- **It does not show that SwiftUI is the primary memory cost.** The dominant measured costs are proportional to data volume. The idle cost of the presentation framework itself, for example a minimal SwiftUI menu-bar app compared with an AppKit status item, has not been measured.
- **It does not establish an idle CPU or energy profile.** Background wake-ups from polling, stream restarts and snapshot recomputation are identified from source but not measured.
- **It does not cover synthetic workloads or other machines.** Baseline measurements across workload profiles are proposed in §11.

## 4. Architecture alternatives

### 4.1 Candidates

| ID | Description |
|---|---|
| A0 | Optimize the existing Swift architecture: keep the SwiftUI and AppKit app and the current storage and accounting model; add streaming compaction, bounded ingestion, demand-driven presentation and tighter resource lifecycles. |
| A1 | Native Swift: Swift throughout, demand-driven presentation, and scalable embedded storage where justified (A1-J or A1-S, §5). The research framed A1 with an AppKit-based presentation layer. Whether presentation should actually move from SwiftUI to AppKit is not assumed; it depends on an equivalent-workload comparison (§11). |
| A2 | Hybrid: a Rust domain and data-processing core behind a narrow FFI boundary, with Swift and AppKit presentation. |
| A3 | Native Rust: a Rust application using AppKit through Objective-C bindings such as `objc2-app-kit`. |
| A4 | Rust GUI toolkits: GPUI, Slint, egui or Iced. |
| A5 | Other native or custom-rendered approaches, such as Objective-C, C, or custom rendering with libraries such as Raylib or SDL. |

### 4.2 Comparison

This comparison is qualitative. No alternative was prototyped or benchmarked, and the report deliberately assigns no scores.

| Criterion | A0 | A1 | A2 | A3 | A4 | A5 |
|---|---|---|---|---|---|---|
| Memory safety | Safe Swift by default; leaks remain possible, for example through reference cycles | Same as A0 | Rust safety inside the core; the FFI boundary needs unsafe code; Swift presentation unchanged | Rust, but AppKit calls go through unsafe bindings | Safe Rust APIs; toolkit internals vary | C and Objective-C do not provide language-level memory safety |
| Resource-efficiency potential | Lower peaks; retained state still grows with history | High, if working sets are bounded by design | Similar data-side potential to A1, plus marshalling across FFI | Possibly low UI overhead; unproven | Unproven for an idle menu-bar app | Unproven |
| Platform integration | Native | Native | Native UI | Native APIs, with manual lifecycle concerns | Non-native widgets; menu-bar, accessibility and system integration must be rebuilt or bridged | Varies |
| Dependency exposure | None new | System SQLite, already linked | Rust toolchain, FFI bindings, two build systems | Rust crates for Objective-C interoperability | Toolkit dependencies, several of them pre-1.0, experimental or frequently breaking | Varies |
| Scalability | Limited by full-history residency | Designed for bounded queries | Comparable to A1 with the same storage design | Comparable to A1 with the same storage design | As A3 for data; UI unproven | Varies |
| Testability | Existing harness and fixtures | Existing harness, extended | Two languages, two test stacks and FFI contract tests | Existing tests would need rewriting | As A3 | Varies |
| Long-term maintainability | Familiar code base | Familiar language; a new storage layer | Two languages and an FFI boundary | Full rewrite with an unsafe interoperability surface | Full rewrite and toolkit churn | Full rewrite |

### 4.3 Reasoning

**Memory safety.** Safe Swift prevents memory corruption in ordinary code, but neither Swift nor Rust guarantees freedom from leaks. The Swift book explains that a strong reference cycle "prevents the `Person` and `Apartment` instances from ever being deallocated, causing a memory leak in your app" ([The Swift Programming Language: ARC][swift-arc]). The Rust book is explicit: "Preventing memory leaks entirely is not one of Rust’s guarantees, meaning memory leaks are memory safe in Rust" ([Rust Book 15.6][rust-leaks]). It also describes unsafe Rust as a second language "that doesn’t enforce these memory safety guarantees" ([Rust Book 20.1][rust-unsafe]). A Rust core behind FFI, or Rust code that calls AppKit, moves part of the code base outside those checks. The `objc2-app-kit` documentation, for example, notes that when a window is created outside a window controller, "you’re required to call window.releasedWhenClosed(false) to get correct memory management, which is also why the creation methods for NSWindow are unsafe" ([objc2-app-kit][objc2]).

Swift offers an incremental path to stronger guarantees without a rewrite. The Swift 6 language mode diagnoses potential data races as compiler errors ([Swift 6 announcement][swift6]), and opt-in strict memory-safety checking, implemented in Swift 6.2, adds a compiler flag that warns about every use of unsafe constructs in a module ([SE-0458][se0458]). The research recommends evaluating both in stages, separately from any storage change.

**Resource efficiency.** The measured costs come from how much data is resident and how much data each operation touches (§3). A different language does not change either. A Rust core that loaded the full history would scale the same way; a Swift design with bounded working sets would not. A different UI framework does not guarantee a smaller footprint either: no measurement establishes that AppKit would use less memory than SwiftUI in this app, which is why the presentation question is left to an equivalent-workload experiment.

**Platform integration and dependency exposure.** A menu-bar utility depends on platform behavior that native frameworks provide: status items, popovers, accessibility, appearance, login items and window management. Several of the Rust GUI toolkits that were evaluated describe themselves as early-stage or fast-changing. GPUI "is pre-1.0 … so releases can include breaking API changes" ([GPUI][gpui]); "Iced is currently experimental software" ([Iced][iced]); egui "is in heavy development, with each new version having breaking changes" ([egui][egui-lib]). Idle CPU is not the main concern: egui, for example, documents that it "only repaints when there is interaction (e.g. mouse movement) or an animation" ([egui README][egui-readme]). The concerns are maturity, platform integration and long-term dependency exposure for a small, security-conscious project.

**Platform scope.** The direction is macOS-first. `UsageCore` has no UI dependencies and should stay reasonably portable, but the research found no justification for adopting a cross-platform UI toolkit for hypothetical future needs. Plans for other platforms are tracked in the [roadmap](../../ROADMAP.md).

**Why migration cost is not the primary factor.** The research deliberately treated migration effort as secondary: an inferior architecture should not be kept because of past investment. Instead, alternatives were judged on whether they remove a measured cost or add a safety property the current design lacks. On that basis, the language and toolkit alternatives do not justify a rewrite. By themselves they would not address the structural costs, and they would add unsafe interoperability surfaces, new dependencies, or both.

**Status.**

- **A0** is the first optimization sequence and a possible fallback. It is not automatically the final architecture.
- **A1** is the preferred direction (§10).
- **A2** is held in reserve. It would be reconsidered only for a demonstrated material advantage or a confirmed platform requirement.
- **A3, A4 and A5** are not being pursued.

## 5. Storage

### 5.1 Requirements for any canonical store

Whatever the storage design, these properties are required:

- **Single canonical authority.** Exactly one store is the source of truth for usage history. Derived data can be discarded and rebuilt; it never repairs or overrides canonical history.
- **Bounded working sets.** Normal operation, including startup, refresh, queries and compaction, should not require loading the full history into memory.
- **Indexed queries.** Dashboard, trend and limit calculations read only the time range and dimensions they need.
- **Retention.** The 92-day default and its exact logical semantics are preserved. Physical cleanup may lag, but expired records are never visible to product logic.
- **Deduplication.** Duplicates are rejected deterministically by stable identity; the first accepted record wins. Identities held by records that the current version cannot fully interpret stay reserved.
- **Raw-record preservation.** The raw bytes of the ledger's own records, including records and fields that the current version cannot interpret, are preserved instead of being re-encoded from a typed model. This applies to the canonical ledger; it does not mean keeping raw provider logs.
- **Crash recovery.** After a crash or power loss, the store recovers to a valid state. A corrupt or mixed state is never presented as valid.
- **Transaction and publication boundaries.** A change is acknowledged only after it is durable, and readers never observe partially published state.
- **Derived-data invalidation.** Derived data such as aggregates, indexes and caches is bound to the exact canonical state, pricing revision and retention boundary it was computed from, and is invalidated when any of them changes.
- **Migration and rollback.** A migration keeps one explicit authority at every step and has a tested path back.

### 5.2 Options

| Option | Canonical authority | Strengths | Open issues |
|---|---|---|---|
| Existing JSON Lines ledger | One append-only file | Simple and inspectable; raw bytes preserved; strict durability contract implemented and tested | Whole-file load and rewrite; retained memory proportional to history |
| Optimized streaming journal (A0) | The same file, processed as a stream | Lower transient peaks; no new dependency | Queries still need in-memory indexes or full scans unless the query path changes |
| A1-J: journal authority with a rebuildable SQLite projection | The journal | Keeps the existing raw-byte and durability contract for canonical writes; SQLite provides indexed, bounded queries; the projection can be deleted and rebuilt | The projection must be bound to the exact journal state it reflects; two stores to keep consistent; rebuild cost at scale |
| A1-S: SQLite canonical store | The SQLite database | One store; transactional updates and queries; a mature engine | Must meet the raw-byte contract and the application's durability contract (§5.3); recovery, privacy and resource behavior must be shown to be equivalent |

Under A1-J, the projection is a cache with a contract. It records which journal state, or generation, it was built from; readers use it only when that generation matches; and a mismatch, corruption or incomplete rebuild leads to a rebuild from the journal, never to a repair of the journal. Splitting the journal into segments, for example by period so that retention can drop whole segments, is a candidate optimization rather than an accepted design.

A file fingerprint of the kind the current ledger already uses (§2.4) is suitable for detecting ordinary staleness. It is not a cryptographic integrity check and must not be treated as a security boundary.

### 5.3 SQLite durability: what is known and what is not

The application's durability contract (§2.4) is stricter than common defaults: a canonical write is acknowledged only after `F_FULLFSYNC` succeeds, and a failure is reported rather than silently degraded. Apple's `fsync(2)` documentation explains the distinction. `fsync` moves data from the host to the drive, but the drive may write it later and out of order. In contrast: "The F_FULLFSYNC fcntl asks the drive to flush all buffered data to permanent storage. Applications, such as databases, that require a strict ordering of writes should use F_FULLFSYNC …" ([Apple `fsync(2)`][apple-fsync]).

Whether SQLite as the canonical store can meet that contract was examined at four levels.

**Documented configuration behavior** *(External)*

- `PRAGMA fullfsync` is off by default, and the documentation adds: "Only Mac OS X supports F_FULLFSYNC." A separate `checkpoint_fullfsync` flag, also off by default, covers checkpoints and is irrelevant when `fullfsync` is on ([SQLite pragmas][sqlite-pragma]).
- For WAL mode, the documentation warns: "A transaction committed in WAL mode with synchronous=NORMAL might roll back following a power loss or system crash." Transactions remain durable across application crashes. With `synchronous=FULL` in WAL mode, the WAL file is synced after each commit ([SQLite pragmas][sqlite-pragma-sync]).
- WAL mode uses additional `-wal` and `-shm` files, and "All processes using a database must be on the same host computer" ([SQLite WAL][sqlite-wal]).
- "SQLite assumes that the operating system that it is running on works as advertised" ([SQLite atomic commit][sqlite-atomic]).

**Upstream source behavior** *(External; SQLite source as mirrored on GitHub, at a pinned commit)*

- If `F_FULLFSYNC` is requested and the `fcntl` call fails, SQLite falls back to `fsync()`. The accompanying comment says such a failure should not be possible on a local file system and indicates that the file system does not support it ([`os_unix.c` L3835–3849][sqlite-fullfsync-fallback]). The caller is not told that the fallback happened.
- When SQLite syncs the directory after creating a file, it ignores errors. The source comment explains: "Many systems (examples: AIX) are unable to fsync a directory, so ignore errors on the fsync" ([`os_unix.c` L3957–3974][sqlite-dirsync]).
- New database files default to permissions `0644`, adjusted by the process umask ([`os_unix.c` L167][sqlite-perms]). Journal and WAL files are created with the database file's permissions where possible ([L6456–6477][sqlite-sidecar-perms]), and the `-shm` file is opened with the database file's mode ([L5053–5058][sqlite-shm-perms]). Permissions of these sidecar files therefore need to be checked while the files exist, not only after they are removed.

**Application requirements** *(Source)*

Canonical writes require `F_FULLFSYNC`, with failure reported rather than downgraded. If the directory sync after a rename fails, the outcome is treated as uncertain and reconciled on the next load; it is neither acknowledged nor rolled back (§2.4).

**Unverified** *(Hypothesis)*

The behavior of the SQLite library shipped with macOS has not been verified: its version, its compile-time options, and whether it follows upstream in the code paths above. Upstream source does not establish the behavior of the system library, and a command-line probe does not establish the behavior of the library as linked into the application.

**Why `PRAGMA fullfsync` alone is insufficient.** Turning the pragma on, and reading it back as on, does not show that the contract holds:

1. Upstream SQLite silently falls back to `fsync()` when `F_FULLFSYNC` fails. That is the downgrade the contract forbids, and the application is not informed.
2. Directory-sync errors are ignored, so the durability of file creation is not confirmed to the application.
3. Durability also depends on the journal mode and the `synchronous` level; WAL with `NORMAL`, for example, may lose committed transactions after a power loss.
4. The system library may differ from upstream.

A wrapper around SQLite's file-sync interface cannot be assumed to detect a fallback that has already happened inside the underlying implementation. Meeting the contract may require evidence about the exact library in use, failure-injection tests, or a different design.

None of this suggests that SQLite is unreliable. Its transactional guarantees are well documented and widely relied upon. The question is narrower: whether a particular configuration on macOS can satisfy this application's stricter, explicitly observable durability contract for canonical data. Rebuildable derived data, such as the A1-J projection, can use a different durability policy once its non-authoritative status, validation and recovery are explicitly established. A measurement of projection writes must not be presented as equivalent to canonical writes with full durability.

The current direction is to use the SQLite library that macOS already provides. A vendored SQLite build, an additional storage dependency or a substantial custom VFS is not planned and would need separate justification.

### 5.4 Current assessment

- **A1-J is the preferred storage candidate.** It keeps the existing durability and raw-byte guarantees for the authoritative journal and uses SQLite only for bounded, indexed queries over rebuildable data.
- **A1-S is a conditional candidate.** Raw-byte preservation does not by itself rule out SQLite as the canonical store. Eligibility requires a complete raw-byte round trip; demonstrated durability behavior that meets the contract, including tests that inject `F_FULLFSYNC` failures; parity with the canonical accounting contract; safe failure and recovery; and privacy and resource containment, including sidecar files. These requirements are not to be relaxed to make A1-S eligible.
- Neither candidate has been prototyped, benchmarked or accepted. The comparison is planned in the feasibility roadmap (§11, phase 6).

## 6. Security and resource-safety principles

### 6.1 Four failure classes

| Class | Meaning | Typical sources | Prevented by a memory-safe language? |
|---|---|---|---|
| Memory corruption | Access outside valid memory, use after free, or data races on shared memory | Unsafe code, FFI, C libraries | Largely, in safe code; in Swift, data-race checking requires the Swift 6 language mode. Not across unsafe or foreign boundaries. |
| Memory leaks | Memory that is no longer needed but is never released | Reference cycles, caches without eviction, retained windows or observers | No |
| Resource exhaustion | Unbounded but reachable growth of memory, disk, file handles, CPU time or wake-ups | Inputs sized by external files, unbounded queues and caches, full-history structures | No |
| Sensitive-data disclosure | Usage data, file paths or credentials exposed beyond their intended boundary | Logs, error messages, file permissions, exports, subprocesses, network access | No |

A memory-safe language addresses the first class. The other three are design problems that must be handled explicitly in any language.

### 6.2 Principles

1. **Memory-safe implementation.** Keep code in safe Swift. Isolate, minimize and review any unsafe pointer, C or FFI code. Adopt the Swift 6 language mode and strict memory-safety checking in stages, each evaluated on its own and not combined with storage changes.
2. **Explicit ownership and lifecycle.** Every cache, window, observer, timer and file-system stream has a defined owner and a defined release point.
3. **Bounded allocations, queues and caches.** Inputs read from external files have size limits, batches have maximum sizes, and caches have eviction rules. Bounds apply to retained state, not only to transient buffers.
4. **Checked arithmetic.** Counters and sizes read from external files are combined with explicit overflow handling.
5. **Cancellation and backpressure.** Long-running work can be cancelled, and refresh requests coalesce instead of queueing without limit.
6. **Least privilege.** Read only what accounting requires, run without elevated privileges, and create application data with restrictive permissions, including temporary and sidecar files.
7. **Data minimization.** Store the usage metadata that accounting needs and nothing more. Derived and exported data follow the same boundaries.
8. **Minimal dependencies.** Prefer platform frameworks and libraries already in use. Every new dependency needs a specific justification.
9. **Reliable persistence and recovery.** Acknowledge only durable writes, fail closed on canonical data that cannot be verified, and reconcile uncertain outcomes instead of guessing.
10. **Controlled subprocess boundaries.** Where external executables are launched, their identity, arguments, environment, output size, lifetime and cancellation are explicit and bounded.
11. **Safe handling of malformed input.** Malformed or oversized records must not crash the app, cause silent data loss, or make incomplete data look complete. They are rejected with a visible signal.

These principles reduce risk; they do not make the application free of defects, and this report does not claim that the current code meets every one of them. In line with the project's [security policy](../../SECURITY.md), this report does not describe unremediated security findings. Please report suspected vulnerabilities privately as described in that policy.

## 7. Lessons from the Selective Architectural Rebuild research

A separate research track examined two candidate product increments: an appearance update for the menu-bar badge, with neutral ink and per-provider custom labels (Appearance V2-A), and a read-only data contract for a possible future macOS widget (Widget V0). It asked how much of the existing implementation should be rebuilt to deliver them. Its central lesson applies beyond these two features: sometimes the safest and simplest solution is to preserve a working subsystem, reduce the changed surface, and improve its input and verification boundaries.

1. **Preserve working subsystems; change their inputs.** The existing badge renderer works and is covered by tests. The preferred appearance candidate leaves the renderer's code unchanged. Where neutral ink is needed, it uses the values the code already defines, 0.98 on a dark menu bar and 0.15 on a light one ([`Appearance.swift` L43–48][src-ink]), and it supplies custom labels through the short-code text that the renderer already draws ([`MenuBarBadge.swift` L65][src-badge-code]).
2. **Reduce the changed surface and make boundaries explicit.** Product semantics, such as which ink applies or what a label may contain, are decided in small pure functions with an explicit, exhaustive case table and no implicit default. The renderer only draws. A unit test of such a function does not prove that production code calls it correctly, so wiring is demonstrated by tests that fail when the wiring is deliberately broken. Text searches of the source act only as tripwires.
3. **Bound untrusted input in every unit that matters.** In the candidate design, custom labels are limited in grapheme clusters, Unicode scalars and UTF-8 bytes. Line breaks and tabs are normalized, disallowed control characters are handled by a documented policy, legitimate Unicode such as emoji sequences is preserved, and an empty result falls back to the default. A character count does not guarantee pixel width, so display width needs its own deterministic rule. Custom text never changes provider identity, sort order or accessibility identity.
4. **Avoid increasingly complex pixel oracles.** Pixel-comparison oracles for rendered badges became complex and brittle. Byte identity of the unchanged renderer, together with type-level constraints on its inputs, gave stronger evidence with less machinery. The earlier pixel-oracle work is kept as fallback evidence rather than extended.
5. **Do not add state before it has a consumer.** No production widget projection, generation tracking or transport is built until an actual widget consumes it. For now, the data contract is specified and checked against handmade, immutable fixtures. If it is implemented, the snapshot is created where a real refresh returns. It carries the canonical period that the same aggregation used, its generation time, cost provenance with a one-way "estimated" flag (an estimated value is never presented as exact), recorded usage rather than claims of complete coverage, and only allowlisted, minimal provider data. Rows with zero tokens but non-zero cost are kept. Validation happens before filtering, and invalid input marks the whole snapshot invalid instead of producing a substitute zero.
6. **Preserve canonical accounting and honest data semantics.** New presentation features consume canonical accounting results; they do not recompute or reinterpret them.

The track summarized its approach as: do not move correct code for testability, do not add state to support claims, and rely on byte identity and types.

These conclusions are about method. Neither the appearance update nor the widget contract has passed feasibility or production acceptance.

## 8. Scalability strategy and budgets

> **Optimize for individuals. Engineer for scale. Fail safely at the limits.**

AI Pet Usage is a local-first tool that runs on an individual developer's machine. Most users have modest history, a few have very heavy history, and the app must remain safe for both.

### 8.1 Workload profiles

These are engineering profiles used to design and test the system. They are not statistics about the user population. Events are canonical usage events within the retention window; project and model counts are treated as independent dimensions.

| Profile | Events | Projects | Models | Role |
|---|---:|---:|---:|---|
| Light | 10,000 | 100 | 50 | Primary target |
| Normal | 100,000 | 1,000 | 200 | Primary target |
| Heavy | 1,000,000 | 10,000 | 1,000 | Scalability target |
| Extreme | 10,000,000 | 100,000 | 10,000 | Containment and resilience testing |
| Stress | 50,000,000 | 500,000 | 50,000 | Containment and resilience testing |

- **Light and Normal** are the primary targets: ordinary use must be efficient.
- **Heavy** is the scalability target: the design must stay responsive and bounded.
- **Extreme and Stress** test containment and resilience. The app should keep resources bounded, stay responsive, support cancellation and fail safely, degrading visibly rather than crashing or losing data, even if it cannot complete every operation immediately.

Resource efficiency for ordinary users is not to be sacrificed to optimize the extreme profiles. The proposed baseline (§11) also measures an empty ledger and an intermediate point of 200,000 events.

### 8.2 Initial targets

The following targets frame the research. They are aspirational: not measured results, not release gates and not promises. They will be replaced by evidence-based budgets after the baseline measurements.

| Metric | Light | Normal | Heavy |
|---|---|---|---|
| Idle physical footprint | 20–35 MB | 30–50 MB | up to 80 MB |
| Menu-bar ready | ≤ 500 ms | ≤ 500 ms | ≤ 500 ms |
| Popover open, 95th percentile | ≤ 100 ms | ≤ 100 ms | ≤ 150 ms |
| First usable dashboard | ≤ 200 ms | ≤ 300 ms | ≤ 500 ms |

Idle is to be measured under a defined protocol: a release build, after a period without activity, using physical footprint rather than RSS. The historical figures in §3 were not measured under that protocol. For orientation only: their median footprint of about 150–160 MB, with roughly 186,000 events (between the Normal and Heavy profiles), is about three to five times the Normal target and about twice the Heavy target. Closing that gap is the purpose of the work in §11. Whether these targets are achievable, and at what cost, is not yet known.

## 9. Continuous verification

### 9.1 Layers

| Layer | What it establishes | Status at `a22c2cc` |
|---|---|---|
| Compiler and static checks | Type safety; with the Swift 6 language mode, freedom from data races in safe code; with strict memory-safety checking, warnings for every use of unsafe constructs | Swift 5 language mode; staged evaluation proposed |
| Unit and contract tests | Components meet their specified behavior, including accounting rules | In place: custom harness with 103 registered suites |
| Integration tests | Adapters, ledger, coordinator and pricing work together | Partly in place, using fixtures |
| Property-based and fuzz tests | Invariants hold across generated and malformed inputs | Proposed |
| Differential tests | A new implementation matches the old one, or an independent reference, on the same inputs | Proposed |
| Failure-injection and recovery tests | Correct behavior at write, sync, rename, transaction, checkpoint, publication and recovery boundaries | In place for the current ledger's durability paths; to be extended to any new storage |
| End-to-end tests | The built app behaves correctly from the user's point of view | No automated UI-level tests |
| Performance and scalability tests | Latency and resource use across the workload profiles | Historical, ad hoc measurements only; a systematic baseline is proposed |
| Memory lifecycle and soak tests | Resources are released after use, and long runs do not grow | Historical five-hour observations; repeatable soak tests proposed |
| Migration and rollback tests | Data survives migration and can be rolled back | Proposed; no migration exists yet |

### 9.2 Test execution accounting

A green exit code shows that the test runner exited successfully. It does not show which tests ran. Because suites are registered by hand and alternate modes can bypass the normal suite (§2.6), the project needs evidence of execution, not only of exit status. The proposed mechanism is deliberately small:

- a list of required test identities, controlled by the base revision rather than by the change under test;
- a record of the identities actually executed, with failures and skips stated explicitly and duplicates detected;
- a terminal completion record and the exit status;
- the identity of the exact candidate, binary and fixtures tested; and
- negative controls showing that the mechanism rejects omitted registrations, skipped required tests, stale or duplicate records, truncated output and missing completion records.

A run without verified execution counts as incomplete, not as a pass. This mechanism is proposed; it does not exist yet.

### 9.3 Three different questions

Testing answers three separate questions, and evidence for one does not answer the others:

1. **Does the implementation satisfy the oracle?** The test passes.
2. **Can the oracle detect a wrong implementation?** A deliberately broken variant, such as a mutant or a negative control, makes the test fail.
3. **Does the oracle encode the product contract?** The expected values reflect intended product behavior, checked against the specification rather than against the implementation.

A killed mutant answers the second question, not the third. A differential reference is a point of comparison, not an oracle.

The existing infrastructure, including the harness, the registered suites and fixtures, the durability failure-injection seams and CI on every pull request, is a valuable foundation. The proposed work extends it; it does not replace it and does not introduce a new test framework.

## 10. Preferred direction

> **Native Swift + Bounded Resource Architecture + Single Canonical Authority + Demand-driven UI + Continuous Verification.**

- **Native Swift.** Keep one native process written in Swift, and strengthen its guarantees incrementally with the Swift 6 language mode and strict memory-safety checking.
- **Bounded resource architecture.** Retained memory, transient peaks, query working sets, caches, queues and background work all have explicit bounds and owners. Provider ingestion is bounded in batch size and record size.
- **Single canonical authority.** One store is authoritative for usage history: the journal under A1-J, or SQLite only if A1-S qualifies. Everything else is derived and rebuildable.
- **Demand-driven UI.** Presentation consumes immutable snapshots from a bounded query layer. Work for closed surfaces is not done, while state that must stay current, such as menu-bar totals, pet state and alerts, is kept current.
- **Continuous verification.** Every increment is bound to exact inputs, run against the required tests with execution accounting, and checked with negative controls before it advances.

The diagram below shows the intended structure. Solid arrows are part of the preferred direction; dashed arrows are conditional. The canonical storage authority is always exactly one store. Under A1-J it is the journal, and the SQLite projection is derived from it.

```mermaid
flowchart TD
    SRC["Local usage records written by AI coding tools"] --> ING["Bounded provider ingestion"]
    ING --> ACC["Canonical accounting<br/>identity, deduplication, retention, pricing provenance"]
    ACC --> AUTH[("Canonical storage authority<br/>exactly one store")]
    AUTH -.->|"rebuild, A1-J only (conditional)"| PROJ[("Rebuildable query projection")]
    AUTH --> QRY["Bounded query layer"]
    PROJ -.-> QRY
    QRY --> SNAP["Immutable presentation snapshots"]
    SNAP --> MENU["Menu bar"]
    SNAP --> DASH["Dashboard, on demand"]
    SNAP --> SET["Settings"]
    SNAP -.->|"future consumer (conditional)"| WID["Widget"]
```

## 11. Feasibility roadmap

This roadmap is a proposal. It has no dates, and no phase commits the project to implementing or releasing anything. Each phase freezes its acceptance criteria before it runs and advances only on executable evidence.

1. **Shared verification foundation.** Test execution accounting and negative controls (§9.2), shared by all later phases.
2. **Headless feasibility.** Experiments that need no running app: the appearance logic and label rules; the widget data contract with handmade fixtures; and a probe of the system SQLite library using synthetic scratch databases only. The probe records the actual library version, compile options, pragma defaults and read-back values, WAL and rollback-journal behavior, and file and sidecar permissions while those files exist.
3. **Isolated runtime qualification.** Runtime measurements run only in a structurally isolated environment, such as a virtual machine or a dedicated machine, with synthetic data. Containment is verified before the app is launched. A temporary home directory or data-directory override is not treated as an isolation boundary.
4. **Existing-architecture resource baseline.** Measure the current app with an empty ledger and with 10,000, 100,000, 200,000 and 1,000,000 events. Measurements cover physical footprint and RSS separately; peaks and temporary allocations; cold launch, warm interaction and first data readiness; menu-bar readiness; dashboard latency; CPU and wake-ups; compaction; incremental ingestion; and reclamation after windows close. Evidence-based budgets are set after this baseline.
5. **A0 resource optimizations.** Separate, individually measured increments: streaming compaction that preserves validation, raw bytes, reserved identities, the retention cutoff, durability and locking semantics; bounded ingestion with checked arithmetic; demand-driven presentation; and fewer file-system stream re-creations without losing recovery behavior. Only individually accepted increments are combined.
6. **Canonical storage comparison.** A1-J against the conditional A1-S, covering commit latency and CPU cost; semantic fault injection at write, sync, rename, transaction, checkpoint, publication and recovery boundaries (a killed process is not evidence of power-loss durability); raw-byte round trips; compaction and retention cost; actual durability behavior, including `F_FULLFSYNC` failure; projection corruption and stale-generation recovery; concurrent use by the app and the command-line tool; disk-full and permission failures; and growth of queries, caches, temporary storage and WAL files.
7. **Equivalent-workload native UI comparison.** A minimal AppKit shell gives only a lower bound and is not a fair comparison with the full application. A decision requires a feature-equivalent comparison of physical footprint, relative and absolute savings, CPU and wake-ups, cold and warm startup, window resource reclamation, long-running retention, accessibility and interaction correctness, and code and dependency complexity. Decision thresholds are frozen before evaluation.
8. **Architecture selection.** Select against acceptance criteria frozen in advance. Rejecting one hypothesis, such as a predicted growth rate, does not by itself show that an alternative meets the product budget.
9. **Incremental migration.** Subject to separate authorization, with an explicit authority and a rollback path at every step.

## 12. Methodology and limitations

### 12.1 Method

The research ran as two tracks. **Architecture VNext** covered the overall architecture, storage and resource use. **Selective Architectural Rebuild** covered the appearance and widget increments described in §7. Each track combined independent research by AI models from different model families with:

- verification of material claims against the repository source at a pinned revision;
- verification of external claims against first-party documentation and upstream source; and
- comparative adjudication, in which disagreements were settled by evidence rather than by majority.

In Architecture VNext, mandatory gates were set before candidates were ranked: a single canonical authority, preserved durability, a preserved accounting contract, no regression in privacy or file permissions, and no new process or IPC without a measured need.

### 12.2 Evidence classes

Claims are labeled as described in [How to read this report](#how-to-read-this-report): source-confirmed facts, historical measurements, external documentation, inferences, unverified hypotheses and proposed experiments.

### 12.3 Models and identity

The table distinguishes the model that was requested from the evidence that the requested model actually served the responses.

| Track | Role | Requested model | Served-identity evidence |
|---|---|---|---|
| Architecture VNext | Independent research | xAI `grok-4.7` | Supported: responses reported `grok-4.7-build` |
| Architecture VNext | Independent research | OpenAI `gpt-5.6-luna` | Requested only; not independently confirmed |
| Architecture VNext | Independent research | Google `gemini-helium-xhigh` | Requested only; not independently confirmed |
| Selective Architectural Rebuild | Independent research | Anthropic `claude-fable-5-2` | Supported: response metadata reported `claude-fable-5-2` |
| Selective Architectural Rebuild | Adversarial review | xAI `grok-4.7` | Supported: responses reported `grok-4.7-build` |
| Both | Coordination, verification and adjudication | Anthropic Claude | Not independently confirmed |

In Architecture VNext only one research lane has supported served identity, so this report does not claim confirmed agreement across three model families. In the Selective Architectural Rebuild track, the coordinator and the primary researcher belong to the same model family, so independence there rests on the adversarial review. Agreement between models is not proof. Where the models agreed, the agreement was treated as a reason to verify, not as verification. The SQLite fallback behavior in §5.3, for example, was established by reading the upstream source directly rather than by relying on the research reports.

### 12.4 Limitations

- Architecture VNext produced no new performance measurements. All figures in §3 are historical, come from one machine and one real ledger, were observed rather than controlled, and were taken on builds that differed in more than the fix being evaluated.
- Upstream SQLite behavior does not establish the behavior of the SQLite library shipped with macOS.
- Static source review does not establish runtime behavior, isolation or performance.
- Model agreement does not establish executable correctness. Executable feasibility, performance and recovery verification are still required before any architecture is selected.
- Source references are pinned to commit `a22c2cc`; later revisions may differ.
- This report summarizes research. It is not an architecture decision record, and it does not commit the project to any implementation, migration, schedule or footprint.

## References

Repository source links in this report are pinned to commit `a22c2cc41f429fb6e2010f2073bf7eb96f465902`. External sources were accessed on 23 December 2026; GitHub-hosted external sources are pinned to the commit in the link.

**Repository**

- [AI Pet Usage source tree at `a22c2cc`][rev]
- [Compaction fix, commit `4ab7fe7`][fix-commit]

**Swift, Rust and AppKit bindings**

- [Swift.org: Announcing Swift 6][swift6]
- [The Swift Programming Language: Automatic Reference Counting][swift-arc]
- [SE-0458: Opt-in Strict Memory Safety Checking][se0458]
- [The Rust Programming Language, 15.6: Reference Cycles Can Leak Memory][rust-leaks]
- [The Rust Programming Language, 20.1: Unsafe Rust][rust-unsafe]
- [objc2-app-kit 0.3.2 documentation][objc2]

**GUI toolkits**

- [GPUI README][gpui]
- [Iced README][iced]
- [egui crate documentation][egui-lib] and [egui README][egui-readme]

**Storage and durability**

- [Apple: `fsync(2)` manual page][apple-fsync]
- [SQLite: Pragma statements][sqlite-pragma]
- [SQLite: Write-Ahead Logging][sqlite-wal]
- [SQLite: Atomic Commit in SQLite][sqlite-atomic]
- [SQLite source, `src/os_unix.c`][sqlite-os-unix], from the read-only GitHub mirror of SQLite's official Fossil repository

[rev]: https://github.com/S-E-C-C/ai-pet-usage/tree/a22c2cc41f429fb6e2010f2073bf7eb96f465902
[pkg]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Package.swift
[pkg-swift5]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Package.swift#L1-L6
[pkg-platform]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Package.swift#L10
[src-opencode-sqlite]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/OpenCodeAdapter.swift#L452
[src-app-scenes]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/AIPetUsage/AIPetUsageApp.swift#L17-L39
[src-app-policy]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/AIPetUsage/AIPetUsageApp.swift#L47
[src-petpanel]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/AIPetUsage/PetPanel.swift#L10-L19
[src-appmodel]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/AIPetUsage/AppModel.swift#L10-L12
[src-adapter-protocol]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/Models.swift#L603-L626
[src-models]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/Models.swift#L61-L102
[src-ledger]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageLedger.swift
[src-retention]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/LimitEngine.swift#L31
[src-compact-trigger]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageLedger.swift#L578-L588
[src-retained-view]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageLedger.swift#L873-L890
[src-compaction]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageCoordinator.swift#L854-L870
[src-canon-spec]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/CanonicalLedger.swift#L3-L40
[src-durability-ops]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageLedger.swift#L23-L39
[src-durability-comment]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageLedger.swift#L23-L27
[src-fullfsync-fail]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageLedger.swift#L728-L734
[src-unknown-outcome]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageLedger.swift#L754-L760
[src-flock]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/Persistence.swift#L87-L91
[src-fingerprint]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageLedger.swift#L590-L595
[src-ledger-load]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageLedger.swift#L146-L214
[src-ledger-state]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageLedger.swift#L44-L65
[src-append-sort]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageLedger.swift#L297
[src-refresh-loop]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/AIPetUsage/AppModel.swift#L116-L130
[src-refresh-restart]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/AIPetUsage/AppModel.swift#L127
[src-watch]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/AIPetUsage/AppModel.swift#L134-L143
[src-filewatcher]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/AIPetUsage/FileWatcher.swift#L37-L69
[src-refresh-return]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageCoordinator.swift#L1322-L1324
[src-dashboard-state]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageCoordinator.swift#L1329-L1336
[src-dashboard-limits]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageCoordinator.swift#L1347-L1350
[src-caches]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/UsageCore/UsageCoordinator.swift#L230-L239
[src-dashboard-close]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/AIPetUsage/AppModel.swift#L263-L275
[src-monitor-only]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/AIPetUsage/AppModel.swift#L461-L478
[src-tabview-fix]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/AIPetUsage/DashboardViews.swift#L93-L100
[src-harness]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/usagecore-tests/TestHarness.swift#L57-L79
[src-main-reg]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/usagecore-tests/main.swift#L9
[src-main-bench]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/usagecore-tests/main.swift#L3-L7
[src-durability-tests]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/usagecore-tests/DurabilityTests.swift#L29-L48
[src-ci]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/.github/workflows/swift-tests.yml#L31-L50
[src-ink]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/PetCore/Appearance.swift#L43-L48
[src-badge-code]: https://github.com/S-E-C-C/ai-pet-usage/blob/a22c2cc41f429fb6e2010f2073bf7eb96f465902/Sources/AIPetUsage/MenuBarBadge.swift#L65
[fix-commit]: https://github.com/S-E-C-C/ai-pet-usage/commit/4ab7fe7f95b385a5bdf60a6a04e63aa1a9f06427
[swift6]: https://www.swift.org/blog/announcing-swift-6/
[swift-arc]: https://github.com/swiftlang/swift-book/blob/16a2a4caa408c86fc85bde1e1dfff4745b6e454c/TSPL.docc/LanguageGuide/AutomaticReferenceCounting.md?plain=1#L363-L367
[se0458]: https://github.com/swiftlang/swift-evolution/blob/d0aae69cad105358714847c79c2d4be5f16019fb/proposals/0458-strict-memory-safety.md
[rust-leaks]: https://doc.rust-lang.org/book/ch15-06-reference-cycles.html
[rust-unsafe]: https://doc.rust-lang.org/book/ch20-01-unsafe-rust.html
[objc2]: https://docs.rs/objc2-app-kit/0.3.2/objc2_app_kit/#nswindow
[gpui]: https://github.com/zed-industries/gpui/blob/18a2ce55e600bed1c0ac9f8f6cc1932b4fdbdca3/README.md?plain=1#L13-L15
[iced]: https://github.com/iced-rs/iced/blob/1778a675d3183f40c2e7cc2ab3234fe03cdba734/README.md?plain=1#L44
[egui-lib]: https://github.com/emilk/egui/blob/74e4dac7ac472446af76e8e6ec85581bb777fdfb/crates/egui/src/lib.rs#L5
[egui-readme]: https://github.com/emilk/egui/blob/74e4dac7ac472446af76e8e6ec85581bb777fdfb/README.md?plain=1#L234
[apple-fsync]: https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/fsync.2.html
[sqlite-pragma]: https://www.sqlite.org/pragma.html#pragma_fullfsync
[sqlite-pragma-sync]: https://www.sqlite.org/pragma.html#pragma_synchronous
[sqlite-wal]: https://www.sqlite.org/wal.html
[sqlite-atomic]: https://www.sqlite.org/atomiccommit.html
[sqlite-os-unix]: https://github.com/sqlite/sqlite/blob/cf4fce1aa0cf8ce0c8b998f4fd9d240d6af83f52/src/os_unix.c
[sqlite-fullfsync-fallback]: https://github.com/sqlite/sqlite/blob/cf4fce1aa0cf8ce0c8b998f4fd9d240d6af83f52/src/os_unix.c#L3835-L3849
[sqlite-dirsync]: https://github.com/sqlite/sqlite/blob/cf4fce1aa0cf8ce0c8b998f4fd9d240d6af83f52/src/os_unix.c#L3957-L3974
[sqlite-perms]: https://github.com/sqlite/sqlite/blob/cf4fce1aa0cf8ce0c8b998f4fd9d240d6af83f52/src/os_unix.c#L167
[sqlite-sidecar-perms]: https://github.com/sqlite/sqlite/blob/cf4fce1aa0cf8ce0c8b998f4fd9d240d6af83f52/src/os_unix.c#L6456-L6477
[sqlite-shm-perms]: https://github.com/sqlite/sqlite/blob/cf4fce1aa0cf8ce0c8b998f4fd9d240d6af83f52/src/os_unix.c#L5053-L5058
