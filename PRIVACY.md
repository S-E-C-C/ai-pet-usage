# Privacy

AI Pet Usage is a **local-first** macOS menu-bar app. It reads AI-coding-CLI usage logs that are already on
your Mac and shows quota / cost / activity. This document is the plain-language version
of the boundary; [`docs/DATA_SOURCES.md`](docs/DATA_SOURCES.md) is the exact, file-by-file source of truth
and [`docs/DATA_BOUNDARY.md`](docs/DATA_BOUNDARY.md) is a per-data-class checklist of where each thing can go.

## The promise

- Your usage data **stays on your Mac.** No upload, no telemetry, no account, no login.
- The app **does not extract, retain, write, export, or display** prompt text, assistant message content,
  tool-call payloads, attachments, or auth / credential files. (Log files are scanned as raw text to find
  the usage lines; only the declared usage / metadata fields are pulled out — message content is never
  extracted into the app's data, stored, or shown.) The reviewed exceptions: each opt-in
  monitor you enable reads one credential narrowly — OpenRouter credits and Grok quota from that CLI's
  `auth.json`; Cursor plan usage from a bearer file you maintain, the `CURSOR_ACCESS_TOKEN` environment
  variable, or Cursor's `state.vscdb` — and uses it only as a request header to its one host — see "The network checks" below and
  `docs/DATA_BOUNDARY.md` ‡ §.
- Numbers are honest: provider-reported figures are labelled **high-confidence**, computed ones
  **estimated**, and a reading that is old is labelled **stale**. A genuinely-unknown value is left **blank**,
  not shown as a confident `0` (an expired window that has rolled over reads ~`0%` **labelled estimated** —
  that's a real recovered state, not a faked number).

## What it reads

Read-only, from the documented locations only (full list in `docs/DATA_SOURCES.md`): per-message **token
counts**, model IDs, project paths (cwd), timestamps, and — where the provider exposes them locally —
official **rate-limit percentages** and reset times. It also reads a few narrow labels: your Claude
subscription **plan** (two keys from `~/.claude.json`) and Codex **plan** (a `plan_type` field on its
rate-limit line), and the Grok **tier** label (one field from a billing log line). Claude session lines are parsed through a **narrow decoder** that
declares only those fields — message content is not among them. If you enable the optional OpenRouter
credits monitor (below), it additionally reads **one** API key from opencode's `auth.json` — used only as
the request's `Authorization` header, never stored or shown.

## What stays local, and what you share

- **On disk**, under `~/Library/Application Support/AIPetUsage/`, `ledger.jsonl` (plain text) holds token counts, model IDs, project paths and names, source log paths and times.
  `usage-index.sqlite` (and `-wal`, `-shm`) holds the same except the source log path of each event, plus for each log file its path, how far it was read and parse context.
  `limits-state.json` (plain text) holds limit percentages, reset times and the plan label.
  `cumulative-anchors.json` holds OpenCode totals and, until the next successful refresh, possibly one event per changed session.
  These files are for this user only (mode 0600). The index can be deleted at any time; it is made again from `ledger.jsonl` and the logs are read once from the start.
  These never leave your Mac, but they mean **sharing the raw folder is not as safe as sharing an export.**
- **What you choose to export is redacted at the point of export.** An HTML report **actively redacts**
  project names to a basename and emits **closed-vocabulary** data-quality notes, and never includes prompts
  or message content. Its remaining text fields — model IDs and pricing-source labels — are provider/curated
  values shown after a defensive absolute-path scrub (a path-shaped model ID is reduced to its basename; a
  pricing label containing an absolute path collapses to a fixed placeholder); token counts and limit
  percentages are numbers. (`aipet status` / `aipet sources`
  suppress raw paths and raw error text by default — a custom log location prints as
  `custom root (details hidden)`, errors as a fixed line, `--full` opts back into the raw text for local
  debugging — but they still show project basenames, plan labels and exact times, so prefer an HTML report
  when sharing.)

## The network checks (four, each optional — none sends usage data)

The app itself contacts the network only for these checks — the automatic ones run only if you turn them on, and the update check can also be run manually — and none of them sends usage data:

1. **Update check** (Settings → General): automatic checks against the GitHub Releases API are off by default (turn them on to check about once a day). The headers the
   app sets are `User-Agent: AIPetUsage/<app-version>` and `Accept: application/vnd.github+json` (the
   GitHub API media type) — no OS string, no usage. A manual "Check for Updates…" makes the same request on
   demand, and "View update…" opens the release page in your browser.
2. **OpenRouter credits** (Settings → Providers): an opt-in balance check for people who use opencode with
   OpenRouter prepaid credits. When on, the app reads the OpenRouter API key that **opencode** saved in
   `~/.local/share/opencode/auth.json` (or `$XDG_DATA_HOME/opencode/auth.json` when that variable is set;
   the file is read as bytes; only the `openrouter` entry is decoded —
   no other CLI's credentials are ever materialized) and calls `https://openrouter.ai/api/v1/credits` about
   every 15 minutes and on manual Refresh. The key is sent **only** to openrouter.ai as the `Authorization`
   header over HTTPS (dedicated in-memory session, redirects refused) and is never stored, logged,
   exported, or displayed; the returned credit totals stay in memory and are never written to disk or
   re-sent anywhere. The app deliberately ignores the `OPENROUTER_API_KEY` environment variable.
3. **Grok quota** (Settings → Providers): an opt-in quota check for grok CLI users. When on, the
   app reads the session token the **grok CLI** saved in `~/.grok/auth.json` (or `$GROK_HOME/auth.json`;
   the file is read as bytes; from its `issuer::account` entries only the nested `key` field — plus its
   `expires_at`, used only to deterministically pick the active account — is decoded; the refresh token and
   profile fields are never materialized)
   and calls `https://cli-chat-proxy.grok.com/v1/billing?format=credits` about every 15 minutes and on manual Refresh.
   The token is sent **only** to that host as auth headers (plus `User-Agent: AIPetUsage/<app-version>`;
   no OS string, no usage) over HTTPS (dedicated in-memory session, redirects refused) and is never
   stored, logged, exported, displayed, or **refreshed** — on 401 the app only shows a "run grok once"
   hint and stops calling until the credential file changes or you press Refresh. From the reply the app reads only the weekly usage % (`creditUsagePercent`, the figure `/usage` in the Grok CLI shows as the weekly limit), the period type and the period end dates (`billingPeriodEnd` and `currentPeriod.end`), and shows them on the Grok weekly meter; a reply without the percentage, without a readable future end date, or with a non-weekly or already-ended period, gives no new % (Data Health shows "no usage data") and the meter keeps the last % it had, with its age, until that week's reset time; other results show a fixed status line (for example, login expired or rate limited). The rounded % and reset time are also saved in the desktop widget's snapshot file (see Notes); once the reset time has passed, the % is no longer shown. Provider env vars (e.g. `XAI_API_KEY`) are deliberately ignored.
4. **Cursor plan usage** (Settings → Providers → Cursor, **Show plan usage %**): opt-in, off by default, and
   it asks once for permission (**Allow (api2.cursor.sh)**). When on, the app reads a Cursor login token from,
   in order: a bearer file you maintain (default
   `~/Library/Application Support/AIPetUsage/cursor-dashboard-bearer.txt`, or a path you set), the
   `CURSOR_ACCESS_TOKEN` environment variable, or the plaintext `cursorAuth/accessToken` entry of Cursor's
   `state.vscdb` (opened read-only; if Cursor has it locked, the database is copied to a temporary folder for
   the read and the copy is deleted). It never reads the Keychain. It then calls
   `https://api2.cursor.sh/aiserver.v1.DashboardService/GetCurrentPeriodUsage` about every 15 minutes and on
   manual Refresh. The token is sent **only** to that host as the `Authorization` header over HTTPS
   (redirects refused) and is never stored, logged, exported, or displayed (apart from that temporary,
   deleted database copy). From the reply the app reads only
   the two plan percentages and the billing-cycle dates; the rounded percentages and reset time are also
   saved in the widget's snapshot file.

## Local helpers (programs the app starts — not network calls by the app)

When the Codex provider is enabled (the default) and the Codex CLI is installed, the app starts the Codex CLI's local helper (`codex app-server`) at most about once a minute to read your official Codex rate limits. From its reply the app keeps only the 5-hour and weekly limit percentages, the window lengths that tell those two apart, their reset times, and a sanitized plan label, stored with your other limit readings. The helper is a program from your installed Codex CLI, not part of this app; this document does not describe the helper's own behavior. Turning off the Codex provider disables further official-limit checks. A check already in progress may continue until its existing completion and cleanup process finishes.

**`claude /usage`** (Claude Code limits): when the Claude Code provider is enabled (the default), the `claude` CLI is installed, and the newest Claude limit reading is at least 5 minutes old, the app runs `claude /usage` in a hidden terminal, at most every 5 minutes, and reads the 5-hour, weekly and per-model percentages and reset times off the screen. Each run is a short Claude Code session: the CLI uses its own login and may contact Anthropic, your `SessionStart` hooks and any statusline command you configured run, and Claude Code leaves a small session file under `~/.claude/projects/`. `/usage` is a local command, so no model request is made. The app reads no credential and saves only the percentages and reset times, in `claude-usage-probe.json` in its data folder. There is no separate switch: turning off the Claude Code provider stops it.

Only if you turn them on (both off by default, Settings → Providers), the app also runs:

- **`colab usage`** (Colab credits), about every 15 minutes, on enable and on manual Refresh, to read your compute-unit balance, hourly rate
  and active VMs (it first runs `zsh -l -c "command -v colab"` to find the tool). The Colab CLI uses its own login; the app reads no credential.
- **`agy -p /usage`** (Antigravity plan usage %), at most every 5 minutes, to read your Antigravity
  quota buckets. The agy CLI uses its own login (and may open its own sign-in); the app reads no credential.
  The parsed percentages and reset times are saved in `antigravity-quota.json`; the Gemini Models reading is
  also saved with your other limit readings.

Notes:

- Requests go over the system's standard networking, so — as with any HTTPS call — the contacted host
  receives ordinary connection metadata (such as your IP address) and any system-managed HTTP headers. That
  is not usage telemetry, but it is not zero-metadata.
- These four checks are the app's only outbound integrations; beyond whichever of them you use, the app itself contacts no other host (the helpers above are separate command-line programs).
- For the desktop widget, the app writes a snapshot file, `widget-snapshot.json` (rounded limit
  percentages, reset times, today's totals, and the Colab balance and hourly rate when enabled — no paths,
  prompts, or credentials), to its Application Support folder, the widget's App Group container (signed
  builds), and a per-user `0600` copy under `/Users/Shared/AIPetUsage/<uid>/`.
- The bundled price list is generated offline
  by the maintainer — the pricing pipeline never runs at runtime, and enabling the credits monitor fetches
  your credit totals only, never prices or model catalogs.

## Resetting / deleting

There is no one-click "erase everything" yet. To delete app data: **quit the app**, then remove
`~/Library/Application Support/AIPetUsage/`. That resets the app settings stored there (so any provider you
disabled becomes default-enabled again) but **not** your update-check preferences (those live in macOS
system storage), and it does **not** delete your provider logs (`~/.claude`, `~/.codex`, `~/.grok`) — so the
next refresh may rescan and rebuild. If you set up scheduled export, remove its LaunchAgent and turn off
launch-at-login too.

## Status

Beta software, provided as-is with no warranty. Found a privacy problem? Please report it **privately** —
see [`SECURITY.md`](SECURITY.md). The boundary a change must not cross is enumerated in
[`docs/DATA_BOUNDARY.md`](docs/DATA_BOUNDARY.md).
