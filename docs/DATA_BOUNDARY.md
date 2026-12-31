# Data boundary checklist

This is the explicit boundary: for each class of data, where it is allowed to go. It is what a reviewer or a
user checks the [privacy promise](../PRIVACY.md) against, and what a code change must not quietly widen.
See [`DATA_SOURCES.md`](DATA_SOURCES.md) for the exact files and fields.
See [ADR 0001: Ledger JSONL interior corruption limitation](adr/0001-ledger-jsonl-interior-corruption.md) for the ledger's JSONL corruption limitation and deferred format decision.

Columns:
- **Read?** — does the app read it from your machine at all.
- **Persisted locally** — whether it is written to app storage on disk, and where.
- **HTML report** — whether it can appear in an exported HTML report.
- **Network** — whether it is ever sent off the machine.

| Data class | Read? | Persisted locally | HTML report | Network |
|---|---|---|---|---|
| Prompts, assistant / tool message content, attachments | Scanned as bytes, **not extracted** † | No | No | **No** |
| Auth files, API keys, tokens | **No** — except the reviewed narrow credential rows below (‡, §) | No | No | **No** |
| opencode `auth.json` → the `openrouter` API key (only while the **opt-in** credits monitor is on) | Narrow ‡ | No | No | **Only** as the `Authorization` header to `openrouter.ai` (HTTPS, redirects refused) |
| OpenRouter credit totals (purchased / used / derived remaining) | Received from openrouter.ai (opt-in) | No — memory only | No | Received only; never re-sent |
| Colab CLI OAuth (Keychain `google-colab-cli` or legacy `token.json`) | **No** — subprocess-only; app never reads credentials | No | No | **No** (subprocess uses the CLI's own session) |
| Colab compute-unit balance / burn rate / active VMs | Parsed from `colab usage` stdout (opt-in) | Balance and hourly rate in `widget-snapshot.json` (widget); the rest memory only | No | CLI talks to Google; app does not open its own HTTPS connection |
| Grok CLI `auth.json` → the session token (only while the **opt-in** Grok quota card is on; *Phase 1, shipped* §) | Narrow § | No | No | **Only** as auth headers to `cli-chat-proxy.grok.com` (HTTPS, redirects refused) |
| Grok quota response (received) | Received (opt-in); only `creditUsagePercent` (weekly usage %), the period type and the period end dates (`billingPeriodEnd`, `currentPeriod.end`) are extracted | Rounded % and reset time in `widget-snapshot.json` (widget) | No | Received only; never re-sent |
| Cursor dashboard token — bearer file, env `CURSOR_ACCESS_TOKEN`, or the plaintext `cursorAuth/accessToken` row of `state.vscdb` (only while the **opt-in** Cursor plan usage is on and allowed) | Narrow; never Keychain | No (a locked `state.vscdb` is copied to a temporary folder for the read, then deleted) | No | **Only** as the `Authorization: Bearer` header to `api2.cursor.sh` (HTTPS, redirects refused) |
| Cursor plan usage response (received) | Received (opt-in); only the two plan percentages and billing-cycle dates are extracted | Rounded % and reset time in `widget-snapshot.json` (widget) | No | Received only; never re-sent |
| Antigravity `agy -p /usage` reply (opt-in) | Parsed from the agy subprocess stdout | `antigravity-quota.json`; the Gemini Models reading also as the "Limit percentages" row; `widget-snapshot.json` | As the "Limit percentages" row | App makes no call; the agy CLI talks to Antigravity |
| Codex limit replies from the local `codex app-server` helper | Received over local stdio when Codex is enabled (default) and the Codex CLI is installed | Only percentages, window lengths, reset times and the sanitized plan, as the "Limit percentages" and "Plan" rows | As those rows | Not sent by the app (received from the helper over local stdio; this inventory does not describe the helper's own traffic — see "Local helpers") |
| Per-event **token counts** (usage) | Yes | `ledger.jsonl` (plain text, mode 0600), `usage-index.sqlite` (+ `-wal`, `-shm`, mode 0600) | Yes | **No** |
| **Full local paths** — cwd/`projectId`, `sourcePath`, log-file paths, export folder | Yes | `ledger.jsonl` (project paths and source log paths), `usage-index.sqlite` (+ `-wal`, `-shm`; project paths and each log file's path, except the source log path of each event), `cumulative-anchors.json` (mode 0600; while an OpenCode event is being stored), `settings.json` (export folder), LaunchAgent | **No** (basename only) | **No** |
| Project **names** (basename, redacted) | Derived | `ledger.jsonl`, `usage-index.sqlite` (shown redacted) | Yes | **No** |
| Model IDs | Yes | `ledger.jsonl`, `usage-index.sqlite` | Yes | **No** |
| Limit percentages, reset times, confidence | Yes (when provider exposes) | `limits-state.json` (plain text, mode 0600), `claude-usage-probe.json` | Yes | **No** |
| Plan / subscription-tier label | Yes (narrow) | `limits-state.json` | **No** | **No** |
| Activity timestamps | Yes | `ledger.jsonl`, `usage-index.sqlite` | Yes (times) | **No** |
| App version | — | — | No | **Version only**, in the update-check `User-Agent` |

† **Scanned vs extracted.** To find usage lines, the scanner reads raw log bytes; what is guaranteed is that
message content is **never extracted into the app's data model, retained, written to disk, exported, or
displayed** — only the declared usage/metadata fields are kept. All adapters now
parse their matching session lines through **narrow decoders** that never build undeclared fields — prompts,
message content, instruction blobs — into an object at all. For Codex this matters concretely: rollout
`session_meta` lines carry `base_instructions` and a filter-matched `response_item` line can carry message
content; the previous `JSONSerialization` parse materialized those transiently, the narrow decoder does not.

‡ **The opencode key read, precisely.** Only while the opt-in OpenRouter credits monitor is enabled
(Settings → Providers; **off by default**), and only at request time, the app reads
`~/.local/share/opencode/auth.json` (or `$XDG_DATA_HOME/opencode/auth.json`) — the whole file necessarily
passes through memory as bytes, but only the `openrouter` entry is **decoded**; other entries (any other
CLI's credentials) are never materialized into objects, and the file is refused above 1 MB. The extracted
key lives only inside the single fetch call, goes out **only** as the `Authorization` header to
`https://openrouter.ai` (dedicated in-memory-only session, no cookies, all redirects refused), and is never
persisted, logged, exported, displayed, or placed in a URL/process argument. The `OPENROUTER_API_KEY`
environment variable is deliberately ignored by the app (it could silently select a different account than
the opencode login being monitored). Disabling the toggle cancels in-flight work and clears the in-memory
credit snapshot. Errors render from a fixed closed vocabulary — never raw error/response text.

§ **The Grok token read, precisely (shipped behind its own default-off toggle).** Same reviewed pattern as
the opencode key (‡): read only while that provider's opt-in card is enabled, only at request
time; the file is refused above 1 MB; only the single documented field(s) are **decoded**
(Grok: the nested `key` session token — plus `expires_at`, used only to deterministically pick the
active account — from the `issuer::account` entries of `~/.grok/auth.json`, honoring `GROK_HOME`) — no
other entry is ever materialized. The token lives only inside the single fetch, goes out only
as auth headers to the one hardcoded HTTPS host per provider (all redirects refused), and is
never persisted, logged, exported, displayed, or placed in a URL/process argument. The app
performs **zero token lifecycle management**: it never refreshes or writes back a token (Grok's
refresh rotates the refresh token and would log the user's CLI out); a 401 only renders a fixed
"run `<cli>` once to re-log in" prompt. After a 401, no further network call is made until the
credential file's mtime/size changes or the user manually refreshes. Provider env vars
(e.g. `XAI_API_KEY`) are deliberately ignored, same rationale as `OPENROUTER_API_KEY`.
Disabling a toggle cancels in-flight work and clears that provider's in-memory snapshot. For Grok, the rounded % is also written to `widget-snapshot.json` — see "Widget snapshot" below.
Errors render from the fixed closed vocabulary — never raw error/response text.

### Network egress (four app-direct HTTPS calls, each optional; none sends usage data)

1. The GitHub Releases update check (Settings → General): **automatic** checking is off by default; a manual "Check for Updates…" is always available and makes the same request. Its request body/query carries **no usage data**; the headers the app sets are
   `User-Agent: AIPetUsage/<app-version>` and `Accept: application/vnd.github+json` (the GitHub API media
   type) — no OS, no usage.
2. The **opt-in** OpenRouter credits check (Settings → Providers): `GET https://openrouter.ai/api/v1/credits`
   about every 15 minutes and on manual Refresh, with headers `Authorization` (the opencode key, ‡ above),
   `Accept: application/json`, and `User-Agent: AIPetUsage/<app-version>` — no usage data, no OS string. The
   response (credit totals) stays in memory and is never re-sent, persisted, or exported. Hardcoded HTTPS
   host, system TLS trust; no certificate pinning.
3. The **opt-in** Grok quota check (Settings → Providers → **Grok**):
   `GET https://cli-chat-proxy.grok.com/v1/billing?format=credits` on the same ~15-minute/manual cadence,
   auth headers from the Grok CLI login (§ above) — no usage data sent. From the reply only
   `creditUsagePercent` (the weekly usage % the Grok CLI's `/usage` shows), `currentPeriod.type`,
   `billingPeriodEnd` and `currentPeriod.end` are extracted; they drive the Grok weekly meter and, rounded, the desktop widget's
   `widget-snapshot.json` (see "Widget snapshot" below). A reply without that field, without a readable future end date, or with a non-weekly or
   already-ended period, gives no new % (Data Health shows "no usage data"); the meter keeps the last % it
   had, with its age, until that week's reset time, and never shows it after the reset. Other results show a fixed status line (for example, login expired or
   rate limited).
4. The **opt-in** Cursor plan usage check (Settings → Providers → **Cursor**, **Show plan usage %**;
   default **off**; a one-time **Allow (api2.cursor.sh)** consent; no automatic enable when a bearer file exists):
   `POST https://api2.cursor.sh/aiserver.v1.DashboardService/GetCurrentPeriodUsage` about every 15 minutes
   and on manual Refresh. The token is read only from a user-maintained bearer file, env `CURSOR_ACCESS_TOKEN`,
   or the plaintext `cursorAuth/accessToken` row of Cursor's `state.vscdb` (opened read-only; when the
   database is locked it is copied to a temporary folder for the read and the copy is deleted afterwards)
   — **never Keychain**. The Bearer header is sent only to `api2.cursor.sh`. From the reply only the two
   plan percentages and the billing-cycle dates are extracted; they drive two monthly meters and, rounded,
   the widget snapshot. Turn the sub-toggle off to disable network calls entirely while keeping local log
   metering.

As with any HTTPS request over the system's standard networking, the contacted host also sees ordinary
connection metadata (e.g. IP) and any system-managed headers. Beyond the four calls listed above, the app itself contacts
no other host; the bundled price list is generated offline — the pricing pipeline never runs at runtime. The local helpers below are separate programs and are outside this list.

### Local helpers (subprocesses — not network calls by the app)

The app starts these command-line programs; each may contact its own service with its own login, which this
app never reads.

- **Codex official limits.** When the Codex provider is enabled (the default) and the Codex CLI is installed, the app starts the Codex CLI's local helper (`codex app-server`) at most about once a minute to read your official Codex rate limits. From its reply the app keeps only the 5-hour and weekly limit percentages, the window lengths that tell those two apart, their reset times, and a sanitized plan label, stored with your other limit readings. The helper is a program from your installed Codex CLI, not part of this app; this document does not describe the helper's own behavior. Turning off the Codex provider disables further official-limit checks. A check already in progress may continue until its existing completion and cleanup process finishes.
- **Claude Code limits** (`claude /usage`): when the Claude Code provider is enabled (the default), the `claude` CLI is installed, and the newest Claude limit reading is at least 5 minutes old, the app runs `claude /usage` in a hidden terminal, at most every 5 minutes, and reads the 5-hour, weekly and per-model percentages and reset times off the screen. Each run is a short Claude Code session: the CLI uses its own login and may contact Anthropic, your `SessionStart` hooks and any statusline command you configured run, and Claude Code leaves a small session file under `~/.claude/projects/`. `/usage` is a local command, so no model request is made. The app reads no credential and saves only the percentages and reset times, in `claude-usage-probe.json` in its data folder. There is no separate switch: turning off the Claude Code provider stops it.
- **Colab credits** (opt-in, off by default — Settings → Providers): runs `colab usage` about every
  15 minutes, on enable and on manual Refresh (and `zsh -l -c "command -v colab"` to locate it). Only the
  three labeled stdout fields are parsed; the balance and hourly rate also go to the widget snapshot.
- **Antigravity plan usage %** (opt-in, off by default — Settings → Providers → **Antigravity**): runs
  `agy -p /usage --output-format json` at most every 5 minutes during refresh. The parsed bucket
  percentages and reset times are saved in `antigravity-quota.json` (deleted when the toggle is turned
  off); the Gemini Models reading is also saved with your other limit readings, and the widget snapshot
  carries it.

### Widget snapshot

To feed the desktop widget, the app writes `widget-snapshot.json` (rounded limit percentages, reset and
"as of" times, today's token and cost totals, and the Colab balance/rate when enabled — no paths, prompts,
or credentials) to Application Support, the widget's App Group container when signed, and a per-user `0600`
copy under `/Users/Shared/AIPetUsage/<uid>/`. See `docs/macOS_WIDGET.md`.

### Not share-hardened

`aipet status` and `aipet sources` are convenience CLI output. Their **default** output suppresses raw
local paths and raw error text (custom roots print as `custom root (details hidden)`; errors print a fixed
line; data-quality notes go through the closed-vocabulary templates; every dynamic string is
control-character-stripped) — but it still shows project **basenames**, plan labels, usage numbers and
exact times, so it is **not** a public share artifact. `--full` opts back into raw paths and raw error
text for local debugging (with a stderr warning). For anything you paste publicly, use a
default HTML report — that is the paste-hardened artifact.

### The contributor rule

A change may not move a **No** to **Yes** in the *HTML report* or *Network* columns without
review — that is the boundary this file exists to protect. Message content must stay **No** everywhere, and
auth material stays **No** everywhere except the reviewed credential rows above (the opencode key ‡, the
Grok token §, and the Cursor dashboard token): each may appear **only** as auth headers of its own opt-in request to its one
hardcoded host, never in storage, reports, or any other host. (The one transient exception: when
Cursor's `state.vscdb` is locked, the database — which holds the token — is copied to a temporary folder for the
read and deleted afterwards.) "Usage token counts" (allowed in ledger/report) are **not** the same as
"auth tokens / keys". See [`CONTRIBUTING.md`](../CONTRIBUTING.md) and
[`ADAPTER_CONTRACT.md`](ADAPTER_CONTRACT.md).
