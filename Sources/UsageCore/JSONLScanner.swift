import Foundation

/// 逐行 log 檔(JSONL 與 Cursor 的 .log)的增量讀取:從既有位移續讀、只回傳「完整行」,並以位元組層級預過濾,
/// 避免對無關的大行(附件、快照)做 JSON 解析。
public enum JSONLScanner {

    public struct LineHit {
        public let data: Data
        /// 行起點在檔案中的位移,可作為穩定事件識別的一部分。
        public let byteOffset: Int64
    }

    /// 已存的掃描標記是否還屬於 `url` 這個檔。inode 的讀法與取捨跟 `CursorIdeAdapter` 相同:
    /// 兩邊都已知且不同才捨棄標記(呼叫端從 byte 0、空的上下文重讀)。
    /// 舊狀態沒有 inode,或這次讀不到 → 標記照留,不強制重讀,並由呼叫端把現在的 inode 寫回去。
    struct ScanResume {
        var mark: FileScanMark?
        var inode: String?
        var savedInode: String?

        func isUnchanged(size: Int64) -> Bool {
            guard let mark else { return false }
            return mark.size == size && mark.offset == size
        }

        func startOffset(size: Int64) -> Int64 {
            guard let mark, mark.offset <= size else { return 0 }
            return mark.offset
        }

        /// 位移仍落在檔內才沿用上下文;換檔或截斷(offset > size)回 nil,基準重新起算。
        func contextForResume(size: Int64) -> [String: String]? {
            guard let mark, mark.offset <= size else { return nil }
            return mark.context
        }

        func contextRecordingIdentity(_ context: [String: String]?) -> [String: String]? {
            guard let keep = CursorIdeAdapter.inodeToStore(current: inode, saved: savedInode) else { return context }
            var merged = context ?? [:]
            merged["inode"] = keep
            return merged
        }

        /// 檔案沒有新內容、且舊標記還沒有 inode 時,補上現在的 inode。已有 inode 或讀不到則回 nil(不改寫狀態)。
        func markLearningIdentity(size: Int64) -> FileScanMark? {
            guard var updated = mark, updated.size == size, updated.offset == size,
                  savedInode == nil, let inode else { return nil }
            updated.context = (updated.context ?? [:]).merging(["inode": inode]) { $1 }
            return updated
        }
    }

    static func resume(saved: FileScanMark?, url: URL) -> ScanResume {
        let inode = CursorIdeAdapter.inode(of: url)
        let savedInode = saved?.context?["inode"]
        let mark = CursorIdeAdapter.markStillApplies(savedInode: savedInode, currentInode: inode) ? saved : nil
        return ScanResume(mark: mark, inode: inode, savedInode: savedInode)
    }

    /// 讀取 `url` 中自 `offset` 起的新行。`quickFilters` 為 UTF-8 子字串,
    /// 行內至少命中一個才交給 `handler`。回傳新的位移(最後一個完整行之後)。
    @discardableResult
    public static func scan(url: URL, from offset: Int64, quickFilters: [String],
                            handler: (LineHit) -> Void) throws -> Int64 {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        var start = offset
        // 變短(截斷)才在這裡從頭讀。同大小或變大的換檔是另一個 inode,呼叫端先用 resume(saved:url:) 捨棄舊位移。
        if start > fileSize { start = 0 }
        try handle.seek(toOffset: UInt64(start))

        let filters = quickFilters.map { Data($0.utf8) }
        let chunkSize = 1024 * 1024   // read and parsed in one autorelease pool each, so a first scan stays small
        var carry = Data()
        var carryStart = start
        var consumed = start

        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else { return false }
            carry.append(chunk)

            var lineStartIndex = carry.startIndex
            var lineStartOffset = carryStart
            var searchFrom = carry.startIndex
            while let nl = carry[searchFrom...].firstIndex(of: 0x0A) {
                let line = carry[lineStartIndex..<nl]
                let lineLen = Int64(carry.distance(from: lineStartIndex, to: nl)) + 1
                if !line.isEmpty, matches(line, filters: filters) {
                    handler(LineHit(data: Data(line), byteOffset: lineStartOffset))
                }
                lineStartOffset += lineLen
                consumed = lineStartOffset
                lineStartIndex = carry.index(after: nl)
                searchFrom = lineStartIndex
            }
            if lineStartIndex > carry.startIndex {
                carry.removeSubrange(carry.startIndex..<lineStartIndex)
                carryStart = consumed
            }
            return true
        }) {}
        return consumed
    }

    private static func matches(_ line: Data.SubSequence, filters: [Data]) -> Bool {
        if filters.isEmpty { return true }
        for f in filters where line.range(of: f) != nil { return true }
        return false
    }
}
