# Security Policy

AI Pet Usage is a **local-first** macOS menu-bar app. It reads AI CLI usage logs already on your machine
and shows quota / cost / activity. It does **not** upload usage data, has no telemetry, and requires no
account or login. The only outbound network calls the app itself makes are reviewed, optional checks — the GitHub Releases update check (automatic checking off by default; a manual check is always available), and the opt-in OpenRouter credits, Grok quota and Cursor plan-usage checks (each sending its one stored credential only to its one host as request auth headers). When Codex is enabled (the default) and the Codex CLI is installed, the app also starts the Codex CLI's local `codex app-server` helper to read Codex limits, and when Claude Code is enabled (the default) and its limit reading is stale it runs `claude /usage` in a hidden terminal (this starts a short Claude Code session, including your hooks); if you turn them on, it also runs `colab usage` and `agy -p /usage`. See [`PRIVACY.md`](PRIVACY.md) for the privacy
promise in plain language,
[`docs/DATA_BOUNDARY.md`](docs/DATA_BOUNDARY.md) for the per-data-class boundary checklist, and
[`docs/DATA_SOURCES.md`](docs/DATA_SOURCES.md) for exactly what is read.

## Supported versions

This is beta software. Security fixes are made against the latest canonical release (`vX.Y.Z-beta.N` or
later; see [`docs/release/VERSIONING.md`](docs/release/VERSIONING.md)) and `main`. The retired `alpha-v*`
builds receive no fixes. There is no long-term-support branch yet.

## Reporting a vulnerability

**Please report suspected vulnerabilities or data leaks privately — do not open a public issue.**

Use GitHub's private advisory flow:
**[Report a vulnerability »](https://github.com/S-E-C-C/ai-pet-usage/security/advisories/new)**

When reporting, please include enough to reproduce, but **never include**:

- prompts, assistant messages, or tool payloads,
- API keys, tokens, or auth files,
- full local file paths or project contents.

Redacted evidence (provider, version, error code, the shape of a log line with values replaced) is enough
and is what a fix is built from.

## What is in scope

- An unexpected outbound network call by the app itself (anything beyond the reviewed integrations above — the GitHub update check, the OpenRouter credits check, the Grok quota check, the Cursor plan-usage check). The local `codex app-server` helper the app starts when Codex is enabled (the default) and the Codex CLI is installed is part of the Codex CLI; likewise the opt-in `colab usage` and `agy -p /usage` subprocesses; see [`PRIVACY.md`](PRIVACY.md).
- Any stored credential (the OpenRouter key, the Grok session token, the Cursor token) appearing anywhere other than the
  auth headers of its own opt-in request (a log line, an export, a diagnostic, disk, another host) — other than
  the documented temporary copy of a locked Cursor `state.vscdb`, deleted after the read.
- Prompts / assistant messages / tool payloads / auth files ending up in the ledger, a report, an export,
  or a diagnostic bundle.
- Reading files outside the documented provider log locations (for the opt-in monitors, that means
  anything beyond opencode's `auth.json` / grok's `auth.json` / the Cursor bearer file and `state.vscdb` token row as documented in `docs/DATA_SOURCES.md`).
- Local privilege / TCC issues in the bundled app or the `aipet` CLI.

## What is not a vulnerability

- Estimated numbers being imprecise (Grok tokens are a lower bound; Claude percentages without the
  statusline hook are estimates) — these are documented as estimates, not exact figures. File an accuracy
  issue instead.
- Gatekeeper warning on first launch (the beta is ad-hoc signed, not yet notarized).
