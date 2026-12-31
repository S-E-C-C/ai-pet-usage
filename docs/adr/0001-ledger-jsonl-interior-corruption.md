# ADR 0001: Ledger JSONL interior corruption limitation

## Status

Accepted

## Date

2026-12-31

## Context

`ledger.jsonl` is an append-only JSONL journal: `LedgerJournal.forEachLine` reads non-empty lines and also passes a non-empty final line to the reader when it has no trailing newline (`LedgerJournal.swift:49 (forEachLine)`, `LedgerJournal.swift:64 (forEachLine)`). Appending inserts a newline before a new record when the existing file ends mid-line, so a crash during an append can leave a tolerable trailing partial line (`LedgerJournal.swift:84 (append)`).

That format has no record framing or integrity marker. Therefore it cannot distinguish a tolerable trailing partial line from an unparseable line in the interior caused by bit rot, interleaved writers, or a manual edit. The file stamp detects that the file changed, but is not a content checksum (`LedgerJournal.swift:9 (Stamp)`, `LedgerJournal.swift:32 (stamp)`).

The current read behavior is important: `UsageLedger.fill` decodes readable events, but for a line that cannot decode it increments an `unreadable` count, preserves the raw line in the ledger, and only records its `id` and canonical provider when the line is still a JSON object (`UsageLedger.swift:209 (fill)`, `UsageLedger.swift:215 (fill)`, `UsageLedger.swift:217 (fill)`). A ledger with at least one readable event therefore skips an unreadable interior line without failing the provider. Only a file with no readable events and at least one unreadable line fails as malformed (`UsageLedger.swift:208 (fill)`, `UsageLedger.swift:222 (fill)`). This is the current behavior at commit `4755bb5`, not the stricter #44 rule.

The unreadable marker is stored in the derived SQLite index and is consulted as prior accounting evidence for cumulative providers (`UsageLedger.swift:181 (createTables)`, `UsageLedger.swift:434 (hasUnreadableLines)`, `UsageCoordinator.swift:678 (refresh)`). It is not itself logged, surfaced as a ledger-corruption diagnostic, or counted in dashboard data quality. The dashboard's unparsable-line count is for provider-log scan warnings (`UsageCoordinator.swift:984 (dashboard)`), not these ledger lines. As things stand, an interior-corruption incident can be silently skipped and criterion (a) below cannot reliably fire; making that condition observable is an open gap.

The daily expired-line rewrite is also not a repair mechanism. `deleteExpired` invokes `removeExpiredLines` at most once per day (`UsageLedger.swift:334 (deleteExpired)`, `UsageLedger.swift:351 (deleteExpired)`). During `LedgerJournal.rewrite`, a line whose timestamp cannot be decoded is kept verbatim; a line with a decodable timestamp older than the cutoff is dropped (`UsageLedger.swift:363 (removeExpiredLines)`, `UsageLedger.swift:364 (removeExpiredLines)`, `LedgerJournal.swift:119 (rewrite)`). If the file contains only unreadable lines, `isUsable` rejects the replacement, so the rewrite aborts without replacing the file (`UsageLedger.swift:369 (removeExpiredLines)`, `LedgerJournal.swift:125 (rewrite)`).

## Decision

Defer framed or checksummed ledger records. The clean alternative is framed/checksummed records, such as a length prefix or a per-line CRC, but it is rejected for now because it is a storage-format migration across the privacy-reviewed persistence boundary. It requires explicit owner sign-off, a migration plan, and its own review.

Accepted here means only the decision to defer that format change. It does not accept or bless any divergence in read behavior from #44.

## Consequences

- Empty or missing ledger: `forEachLine` yields no records; `fill` accepts the empty result (`LedgerJournal.swift:51 (forEachLine)`, `UsageLedger.swift:208 (fill)`).
- A file whose only non-empty line is corrupt: no event is found, so `fill` throws `StateReadError.malformed` (`UsageLedger.swift:222 (fill)`).
- A valid last line without a trailing newline: it is passed as a line and can be decoded normally (`LedgerJournal.swift:64 (forEachLine)`, `UsageLedger.swift:210 (fill)`).
- A partial last line: it is passed to `fill`; with other valid events it is skipped and retained, while by itself it causes the malformed-file failure (`LedgerJournal.swift:64 (forEachLine)`, `UsageLedger.swift:215 (fill)`, `UsageLedger.swift:222 (fill)`).
- A corrupt interior line in an otherwise readable file is not repaired, removed, or surfaced as a ledger-corruption count today. The daily rewrite keeps it verbatim (see Context), so its raw bytes stay in the file after that rewrite too; the unreadable metadata can affect cumulative-provider evidence, but the condition is not a direct UI/diagnostic signal (`UsageLedger.swift:215 (fill)`, `UsageLedger.swift:434 (hasUnreadableLines)`, `UsageCoordinator.swift:984 (dashboard)`).
- The app and `aipet` CLI can share and write the ledger: the app constructs a `UsageCoordinator` (`AppModel.swift:101 (init)`), the CLI constructs one too (`main.swift:36 (top-level setup)`), and the CLI enables its write path with `--refresh` under `refresh.lock` (`main.swift:6 (process-safety comment)`, `UsageCoordinator.swift:612 (refresh)`). The coordinator provides a cross-process file lock, but `LedgerJournal` itself has no per-file lock; its stamp checks detect unexpected changes (`LedgerJournal.swift:7 (LedgerJournal)`, `LedgerJournal.swift:32 (stamp)`).
- The widget does not write the ledger: its publisher builds and writes `widget-snapshot.json` (`WidgetSnapshotPublisher.swift:7 (WidgetSnapshotPublisher)`, `WidgetSnapshotPublisher.swift:21 (publish)`).

## Rejected alternative

Adopt framed/checksummed records now (length-prefixed records or a per-line CRC). This is the clean fix for distinguishing a trailing partial append from interior corruption, but it is deferred until the required owner sign-off, migration plan, and review exist.

## Re-entry criteria

Re-enter this decision at the first of:

1. An interior-corruption incident is observed. Because the current mixed-file path can skip the line without a direct signal, observability of this criterion is itself an open gap for the owner.
2. The ledger becomes an input to anything money-adjacent, including billing reconciliation.

## Open question for the owner

The current implementation skips unreadable interior lines when any readable event exists, while the #44 issue rule says interior parse errors should fail closed with the provider marked and no silent repair. The owner must decide whether #44 remains the intended read contract and, if so, separately authorize the code and diagnostic changes needed to enforce it. This ADR does not resolve that discrepancy.

## References

- Issue #51
- Issue #44
