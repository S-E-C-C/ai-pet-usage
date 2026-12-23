import Foundation

/// One-time import of `ledger.jsonl` and `limits-state.json` (versions before `usage.sqlite`). Reads only.
///
/// `scan-state.json` is not used: its marks could hide usage missing from the ledger (a damaged or cut-off file, or an
/// old app version writing meanwhile). The first refresh reads the logs from the start; stored ids prevent double counting.
enum LegacyLedgerImport {
    private static let oldAnchors = "cumulative-anchors.json"
    private static let oldLimits = "limits-state.json"
    /// How much of OpenCode's running totals is in `usage.sqlite`. Older versions keep their own file for their own
    /// ledger, so usage counted by one version is never taken as stored by the other.
    static let anchors = "opencode-anchors.json"

    static func isNeeded(in folder: URL) -> Bool {
        ["ledger.jsonl", oldLimits, oldAnchors].contains { !AtomicJSON.pathIsGenuinelyMissing(folder.appendingPathComponent($0).path) }
    }

    /// Contents and name are on disk before the import commits; a repeated import copies them again.
    static func copyAnchors(in folder: URL, ops: DurabilityOps = .production) throws {
        let source = folder.appendingPathComponent(oldAnchors), target = folder.appendingPathComponent(anchors)
        guard !AtomicJSON.pathIsGenuinelyMissing(source.path) else { return }
        try Data(contentsOf: source).write(to: target, options: .atomic)
        let file = try FileHandle(forUpdating: target)
        defer { try? file.close() }
        guard fchmod(file.fileDescriptor, 0o600) == 0, ops.syncFile(file.fileDescriptor) == 0,
              ops.syncDirectory(folder.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Runs inside the ledger's creating transaction: a crash or an error leaves no half-imported database behind.
    static func run(from folder: URL, into ledger: UsageLedger) throws {
        try ledger.saveLimits(LimitEngine.importable(from: folder.appendingPathComponent(oldLimits)))
        let ledgerFile = folder.appendingPathComponent("ledger.jsonl")
        guard !AtomicJSON.pathIsGenuinelyMissing(ledgerFile.path) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = ISO8601.parse(text, strict: true) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad timestamp"))
            }
            return date
        }
        var imported = 0, unreadable = 0
        func add(_ line: Data) throws {
            try autoreleasepool {
                if let event = try? decoder.decode(UsageEvent.self, from: line) {
                    imported += try ledger.insert([event])
                    return
                }
                // A cut-off last line, or a row this version cannot read: skipped here, still in the old file.
                unreadable += 1
                if let row = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                   let provider = row["providerId"] as? String {
                    try ledger.noteUnreadableLine(providerId: provider)
                }
            }
        }
        let file = try FileHandle(forReadingFrom: ledgerFile)
        defer { try? file.close() }
        var rest = Data()
        // The read is inside the pool too: on the main thread its buffers would otherwise stay until the app quits.
        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
            rest.append(chunk)
            let lines = rest.split(separator: 0x0A, omittingEmptySubsequences: false)
            for line in lines.dropLast() where !line.isEmpty { try add(Data(line)) }
            rest = Data(lines.last ?? Data())
            return true
        }) {}
        if !rest.isEmpty { try add(rest) }
        // Not a ledger at all: refuse, so the user can still rescue the file.
        if imported == 0, unreadable > 0 { throw StateReadError.malformed(underlying: CocoaError(.fileReadCorruptFile)) }
    }
}
