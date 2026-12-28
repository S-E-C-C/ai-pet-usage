<div align="center">

# 🐾 AI Pet Usage

**A light macOS menu-bar monitor for AI usage — limits, tokens, cost, and history.**

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)
![Swift 5](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white)
![SwiftUI + AppKit](https://img.shields.io/badge/UI-SwiftUI%20%2B%20AppKit-6E4AFF)
![Local-first](https://img.shields.io/badge/privacy-local--first-2EA043)
[![License: AGPL-3.0-only](https://img.shields.io/badge/license-AGPL--3.0--only-blue)](LICENSE)
![status](https://img.shields.io/badge/status-ACTIVE-7aa2ff)

Your limits at a glance in the menu bar — no dashboards to open, no commands to run.

**English** · [繁體中文](README.zh-Hant.md)

</div>

**Implemented and running.** A SwiftUI/AppKit menu-bar app, built from scratch. The repo contains the working app (SwiftPM, [`Sources/`](Sources)) plus the docs that matter most: exactly which local files are read and why ([`docs/DATA_SOURCES.md`](docs/DATA_SOURCES.md)) and where the project is headed ([`ROADMAP.md`](ROADMAP.md)).

## ✨ Highlights

- 🍎 **Native macOS** — SwiftUI + AppKit menu-bar app.
- 📊 **Four pages, not one crowded dashboard** — Today (usage and limits per agent), Projects, Models, and Trends with a usage heatmap and streaks.
- 🔌 **Provider adapters** — Codex and Claude Code (with official 5h/weekly limits); **Cursor IDE** and Grok Code enabled by default (token usage from local logs; no subscription-% limits from the IDE for Cursor or Grok); **Agy** (off by default — Settings → Providers; per-turn tokens from `~/.gemini/antigravity-cli/brain` transcripts); **OpenCode** (off by default — Settings → Providers; token usage + opencode-reported cost per project/model from its local SQLite, read strictly read-only with a runtime column allowlist).
- 💳 **OpenRouter credits (opt-in, off by default)** — running opencode on OpenRouter prepaid credits? Turn on Settings → Providers → OpenRouter credits to see your remaining balance (with a bar and its age) in the menu-bar dropdown. Reads only opencode's stored key, talks only to openrouter.ai, persists nothing — details in [`docs/DATA_SOURCES.md`](docs/DATA_SOURCES.md).
- 🧮 **Local ledger + limit engine** — quota, reset windows, token burn rate, and per-model costs from a pricing registry that is sourced & dated per entry.
- 📄 **Offline HTML report export** — a local, offline-readable snapshot of Today, Limits, Projects, pricing assumptions, and data-quality notes.
- 🖥️ **macOS desktop widget** — small, medium, and large sizes showing each provider's 5h and weekly limits. A weekly value older than 30 minutes (Claude, Antigravity, Cursor) is drawn dimmed and VoiceOver reads its age ("as of 10h ago"), the same as the menu bar. Signing and install notes: [`docs/macOS_WIDGET.md`](docs/macOS_WIDGET.md).
- 🪶 **Light** — usage history stays in `ledger.jsonl` on disk, and only logs that changed are read, so memory use does not grow with your history: about 20 MB after a start, under 40 MB after days of running.
- 👀 **Live updates & scheduled exports** — FSEvents file-watching keeps data fresh; report export can run on a schedule.
- 🎨 **Appearance** — Settings → General: System / Light / Dark, font style (System, Rounded, Serif, Monospaced) and text size, dashboard text color (System, High contrast, or custom main/secondary colors), and menu-bar badge options — label style (short codes, short names, or full names), text color (match menu bar, light, dark, or custom), and an optional per-provider badge label.
- ⌨️ **Headless `aipet` CLI** — status and reports from the terminal.

## 📦 Install (beta)

> [!WARNING]
> **Known installation issue — v0.1.0-beta.3**
>
> On one tested macOS 26.5 system, the Homebrew-installed Beta.3 app was rejected by Gatekeeper on first launch and **moved to the Trash** by macOS. The app was *moved rather than deleted*, and **may still be recoverable if it remains in the Trash**. This build is ad-hoc signed and **not notarized**; it should not be treated as a Developer ID–signed, notarized macOS distribution.
>
> - This is a **confirmed incident on the tested system**, not a claim that all macOS installations will fail.
> - The incident does **not** establish that Apple classified the app as malware.
> - The published Git tag and ZIP artifact have **not changed**.
> - Developer ID signing and notarization are **planned for a future release**. No release version or date is committed.
>
> The general **Open Anyway** guidance below may not resolve this particular failure. If macOS moves the app to the Trash, do not disable system security protections or remove quarantine as a routine workaround.

**Homebrew (Apple Silicon)** — recommended:

```bash
brew install --cask S-E-C-C/tap/ai-pet-usage
```

This handles install, `brew upgrade`, and `brew uninstall`. **Or** grab the latest `AI-Pet-Usage-…-arm64.zip` from [Releases](https://github.com/S-E-C-C/ai-pet-usage/releases) and drag the app to Applications.

**Coming from a legacy `alpha-v*` build?**

- The in-app updater in those builds doesn't see the Beta line.
- Homebrew users: run `brew upgrade --cask ai-pet-usage` (or `brew reinstall --cask ai-pet-usage`).
- Zip users: download the latest release.

The retired versions are listed in [`docs/release/LEGACY-ALPHA-HISTORY.md`](docs/release/LEGACY-ALPHA-HISTORY.md).

Build from source (about a minute; required for Intel Macs):

```bash
git clone https://github.com/S-E-C-C/ai-pet-usage.git
cd ai-pet-usage
Scripts/build-app.sh
open "dist/AI Pet Usage.app"
```

- **Requirements**: macOS 14+. The Homebrew cask and the prebuilt zip are Apple Silicon; building from source needs the Xcode Command Line Tools (`xcode-select --install`).
- **First launch**: the beta is ad-hoc signed and **not notarized**, so macOS blocks it the first time (on the tested macOS 26.5 this block instead moved the app to the Trash — see the known-installation-issue warning above). Try to open the app, then go to **System Settings → Privacy & Security** and choose **Open Anyway** (only if you trust the release). Homebrew does *not* remove this one-time approval — only Developer ID notarization would (planned).
- The app lives in the menu bar; enable **launch at login** in Settings if you want it always on. It can **check GitHub for updates** (opt-in — Settings → General → *Automatically check for updates*; a version check only, no usage data is sent), or check on demand from the menu bar.
- Developer ID–signed/notarized downloads are planned (see [`ROADMAP.md`](ROADMAP.md)).

### Claude Code limits

Nothing to set up. When the Claude Code provider is on and the `claude` CLI is installed, the app runs `claude /usage` in a hidden terminal at most every 5 minutes and shows the 5-hour, weekly and per-model percentages it prints. Without a usable reading there is no percentage; the app never guesses one from token counts. If you installed the statusline hook of an earlier version (`claude-statusline-hook.sh`), set `statusLine` in `~/.claude/settings.json` back to your own command, or remove it: this version no longer ships or reads it.

## 🚀 Build & run

```bash
Scripts/swiftpm.sh build                 # build everything
Scripts/swiftpm.sh run usagecore-tests   # run the test suite
Scripts/build-app.sh                     # produce dist/AI Pet Usage.app
open "dist/AI Pet Usage.app"

.build/debug/aipet status                # headless status (CLI)
.build/debug/aipet report --out r.html   # headless HTML export
```

> [!IMPORTANT]
> Always build through `Scripts/swiftpm.sh`, not bare `swift build`.

<details>
<summary>Why the wrapper exists (dev-machine CommandLineTools quirks)</summary>

This machine's CommandLineTools installation has two version-mismatch defects (a stale `PackageDescription.private.swiftinterface` and a duplicate `SwiftBridging` modulemap) that the wrapper works around per-invocation without touching system files. A CLT reinstall (`sudo rm -rf /Library/Developer/CommandLineTools && xcode-select --install`) makes the workarounds auto-disable. The CLT also lacks XCTest, so tests run as the `usagecore-tests` executable with an XCTest-compatible mini harness.

</details>

## 🗂️ Repository layout

| Path | What lives there |
| --- | --- |
| [`Sources/UsageCore`](Sources/UsageCore) | Provider adapters, ledger, limit engine, pricing, HTML report — no UI dependencies, so the parser logic can be reused by a CLI or Tauri build later. Model prices live in [`model-prices.json`](Sources/UsageCore/Resources/model-prices.json) (sourced & dated per entry; see [`docs/DATA_SOURCES.md`](docs/DATA_SOURCES.md)). |
| [`Sources/AIPetUsage`](Sources/AIPetUsage) | The macOS app: menu bar, the pages, settings. |
| [`Sources/aipet`](Sources/aipet) | Headless CLI for verification and scripting. |
| [`Sources/usagecore-tests`](Sources/usagecore-tests) | Test suite with synthetic fixtures. |
| [`docs/DATA_SOURCES.md`](docs/DATA_SOURCES.md) | Exactly which local files are read, and why. |

## 🛡️ Privacy — local-first by default

- ✅ Reads only known local usage files or user-configured paths.
- 🚫 Does not upload usage data. The app itself makes four kinds of optional network check, and none sends usage data: the GitHub update check (automatic checking is off by default; you can also check manually at any time — Settings → General), and the OpenRouter credits, Grok quota and Cursor plan-usage checks (opt-in, off by default — Settings → Providers). Separately, when Codex is enabled (the default) and the Codex CLI is installed, the app starts the Codex CLI's local `codex app-server` helper to read your Codex limits; when Claude Code is enabled (the default) and its limit reading is stale, it runs `claude /usage` in a hidden terminal (a short Claude Code session, including your hooks and statusline command); and — only if you turn them on — it runs `colab usage` and `agy -p /usage`. The full per-integration boundary is in `docs/DATA_BOUNDARY.md`.
- 🚫 Does not require account credentials — no app account, no login. (The optional OpenRouter, Grok and Cursor checks reuse a credential the CLI or IDE already stored — or, for Cursor, a bearer file you choose to maintain or the `CURSOR_ACCESS_TOKEN` environment variable — only as a request header; the app has no sign-in of its own.)
- 💬 macOS may ask for notification permission when the app starts (notifications are on by default); you can turn notifications off in Settings → General.
- 🧩 Provider adapters stay isolated, so data-source changes do not affect the rest of the app.

See [`PRIVACY.md`](PRIVACY.md) for the promise in plain language and [`docs/DATA_BOUNDARY.md`](docs/DATA_BOUNDARY.md) for the per-data-class checklist of where each thing can (and can't) go.

## ⚙️ Concurrency model (app + CLI)

The app and the `aipet` CLI share `~/Library/Application Support/AIPetUsage/`. This is safe by design:

- CLI `status`/`report` are **read-only by default** — they render the usage and limit state already on disk (add `--refresh` to rescan provider logs). Without `--refresh` they write only when the index is missing or does not match the ledger (then they make the index); they never write `ledger.jsonl`. Without write access they still show the stored numbers.
- Every writing phase (app refresh, CLI `--refresh`) takes an exclusive interprocess file lock (`refresh.lock`, flock-based). A process that cannot get the lock within 60s skips the write, reports "refresh skipped" in data-quality notes, and serves cached data.
- Usage events live in `ledger.jsonl`. `usage-index.sqlite` is a disposable copy for queries and can be deleted at any time; it is made again from `ledger.jsonl` and the logs are read once from the start. Event IDs are content-stable, so reading a log twice never counts it twice.

## 🧭 Product direction

A **local-first AI usage monitor** for tools such as Codex, Claude Code, Antigravity, Grok Code, Cursor and OpenCode: limits, reset times, token burn and cost are visible without opening a dashboard or running a command.

The product deliberately avoids a crowded single-page dashboard: usage is separated into pages (Today, Projects, Models, Trends), and the HTML report export is part of the product scope as a local, offline-readable snapshot of the same data.

### Platform & stack

macOS-first; Windows and Linux are planned as the next platform step after the macOS MVP is stable.

- **SwiftUI + AppKit** for the windows, menu bar, notifications, and launch-at-login.
- **A separate usage core** with provider adapters, so the parser logic can later be reused by a Tauri or CLI version.
- **Local JSON or SQLite storage** for settings and usage history.

Provider priority: **v1 core** — Codex and Claude Code · **shipped, limited data** — Grok Code (enabled by default; token usage + plan tier; this app does not yet ingest Grok's official limits) · **research** — Antigravity, if a reliable local data source appears · **v2** — OpenCode.

## 📚 Documentation

| Document | Contents |
| --- | --- |
| [`ROADMAP.md`](ROADMAP.md) | Phased delivery plan from product definition through distribution. |
| [`PRIVACY.md`](PRIVACY.md) · [`docs/DATA_BOUNDARY.md`](docs/DATA_BOUNDARY.md) | Privacy promise (plain language) and the per-data-class boundary checklist. |
| [`docs/DATA_SOURCES.md`](docs/DATA_SOURCES.md) | Exact local files read by each provider adapter and the limit-calculation policy. |
| [`docs/HTML_REPORT_EXPORT_SPEC.md`](docs/HTML_REPORT_EXPORT_SPEC.md) | Local static HTML report export requirements. |

## ⚖️ License

Copyright (C) 2026 F-e-u-e-r

This project is licensed under the [GNU AGPL-3.0-only](LICENSE). All code is original to this repository and carries the same license.

The app reads local data files produced by third-party tools (Claude Code, Codex, and Grok CLI session logs and status files). Reading them does not change their respective ownership or terms, and this project never redistributes their contents — everything stays on your machine (see [`docs/DATA_SOURCES.md`](docs/DATA_SOURCES.md)).
