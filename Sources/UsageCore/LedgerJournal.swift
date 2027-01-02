import Darwin
import Foundation

/// `ledger.jsonl`, the record of all usage: one event per line. Lines are only ever added at the end; expired ones go
/// when the file is rewritten. It is read and written in pieces, so memory use does not grow with it.
///
/// Changes are made while the ledger's write transaction is open, which keeps other processes out.
struct LedgerJournal {
    /// Which contents the file has. Appending changes size and time, replacing changes the inode. The device number is
    /// left out because it can change at a restart.
    struct Stamp: Equatable {
        var inode = 0, size = 0, time = 0
        static let missing = Stamp()

        init() {}
        init(_ st: stat) {
            inode = Int(bitPattern: UInt(st.st_ino))
            size = Int(st.st_size)
            time = st.st_mtimespec.tv_sec &* 1_000_000_000 &+ st.st_mtimespec.tv_nsec
        }
    }

    /// The file is not in the state the caller knows: somebody else wrote to it.
    struct Changed: Error {}

    let url: URL
    var ops = DurabilityOps.production

    private static let newline = UInt8(ascii: "\n")
    private static let pieceSize = 1 << 20

    func stamp() throws -> Stamp {
        var st = stat()
        if stat(url.path, &st) == 0 { return Stamp(st) }
        let error = Self.lastError()
        guard AtomicJSON.pathIsGenuinelyMissing(url.path) else { throw error }
        return .missing
    }

    /// Everything read from now on is on disk, also what a process that stopped halfway had written.
    func confirmDurable() throws {
        guard try stamp() != .missing else { return }
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw Self.lastError() }
        defer { close(fd) }
        guard ops.syncFile(fd) == 0, ops.syncDirectory(folder) == 0 else { throw Self.lastError() }
    }

    /// Calls `body` for each line that is not empty, without its newline. The last line can be cut off.
    func forEachLine(_ body: (Data) throws -> Void) throws {
        guard try stamp() != .missing else { return }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var rest = Data()
        // Read inside the pool: on the main thread the buffers would otherwise stay until the app quits.
        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let piece = try file.read(upToCount: Self.pieceSize), !piece.isEmpty else { return false }
            rest.append(piece)
            let lines = rest.split(separator: Self.newline, omittingEmptySubsequences: false)
            for line in lines.dropLast() where !line.isEmpty { try autoreleasepool { try body(Data(line)) } }
            rest = Data(lines.last ?? Data())
            return true
        }) {}
        if !rest.isEmpty { try body(rest) }
    }

    /// Adds the lines that `body` passes on. When this returns they are on disk; after an error the file is as before.
    func append(after known: Stamp, _ body: ((Data) throws -> Void) throws -> Void) throws -> Stamp {
        var fd: Int32 = -1
        var before = stat()
        var output = Output()
        defer { if fd >= 0 { close(fd) } }
        do {
            try body { line in
                if fd < 0 {   // not before there is something to write
                    fd = open(url.path, O_RDWR | O_CREAT, 0o600)
                    guard fd >= 0, fstat(fd, &before) == 0 else { throw Self.lastError() }
                    // A file just created has no stamp yet; an empty one that was there before does.
                    guard Stamp(before) == known || (known == .missing && before.st_size == 0) else { throw Changed() }
                    fchmod(fd, 0o600)   // local paths: for this user only
                    guard lseek(fd, 0, SEEK_END) >= 0 else { throw Self.lastError() }
                    var last = Self.newline
                    if before.st_size > 0, pread(fd, &last, 1, before.st_size - 1) != 1 { throw Self.lastError() }
                    if last != Self.newline { output.data.append(Self.newline) }   // a cut-off line stays by itself
                }
                output.data.append(line)
                output.data.append(Self.newline)
                try output.flush(to: fd, ifOver: Self.pieceSize)
            }
            guard fd >= 0 else { return known }
            try output.flush(to: fd)
            guard ops.syncFile(fd) == 0, known != .missing || ops.syncDirectory(folder) == 0 else { throw Self.lastError() }
            var after = stat()
            guard ops.statFile(fd, &after) == 0 else { throw Self.lastError() }
            guard Int(after.st_size) == Int(before.st_size) + output.written else { throw Changed() }
            return Stamp(after)
        } catch {
            if fd >= 0, !(error is Changed), ftruncate(fd, before.st_size) == 0 {
                // The old contents again, so also the old time: the index still belongs to them.
                var times = [before.st_atimespec, before.st_mtimespec]
                futimens(fd, &times)
            }
            throw error
        }
    }

    /// Replaces the file by one with only the lines `keep` accepts, byte for byte. After an error before the
    /// replacement the file is as before, and also if `isUsable`, asked at the end, says no.
    func rewrite(from known: Stamp, keep: (Data) throws -> Bool, isUsable: () -> Bool) throws -> Stamp {
        let new = url.appendingPathExtension("tmp")
        unlink(new.path)   // left by a crash
        let fd = open(new.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw Self.lastError() }
        defer {
            close(fd)
            unlink(new.path)   // does nothing after the renaming
        }
        var output = Output()
        try forEachLine { line in
            guard try keep(line) else { return }
            output.data.append(line)
            output.data.append(Self.newline)
            try output.flush(to: fd, ifOver: Self.pieceSize)
        }
        guard isUsable() else { return known }
        try output.flush(to: fd)
        guard ops.syncFile(fd) == 0 else { throw Self.lastError() }
        guard try stamp() == known else { throw Changed() }
        guard ops.renameFile(new.path, url.path) == 0, ops.syncDirectory(folder) == 0 else { throw Self.lastError() }
        var after = stat()
        guard ops.statFile(fd, &after) == 0 else { throw Self.lastError() }
        return Stamp(after)
    }

    private var folder: String { url.deletingLastPathComponent().path }

    static func lastError() -> Error { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    private struct Output {
        var data = Data()
        var written = 0

        mutating func flush(to fd: Int32, ifOver limit: Int = 0) throws {
            guard data.count > limit else { return }
            try data.withUnsafeBytes { bytes in
                var done = 0
                while done < bytes.count {
                    let n = write(fd, bytes.baseAddress! + done, bytes.count - done)  // unwrap-ok: buffer is non-empty inside the loop
                    if n > 0 { done += n } else if n == 0 || errno != EINTR { throw LedgerJournal.lastError() }
                }
            }
            written += data.count
            data.removeAll(keepingCapacity: true)
        }
    }
}
