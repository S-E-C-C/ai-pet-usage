import Foundation
import Darwin

/// Finds log files by walking a folder. Holds nothing between calls and allocates only for names that match.
enum LogFiles {
    typealias File = (url: URL, size: Int64)

    /// Regular files under `root` with this extension that pass `include`. Links inside the folder are not followed;
    /// what cannot be read is skipped. Without `includeHidden`, dot names and Finder-hidden items are left out.
    static func list(root: URL, pathExtension: String, includeHidden: Bool = false,
                     where include: (URL) -> Bool = { _ in true }) -> [File] {
        var found: [File] = []
        walk(root: root, pathExtension: pathExtension, includeHidden: includeHidden) { url, size in
            if include(url) { found.append((url, size)) }
            return true
        }
        return found
    }

    /// Like `list(…).isEmpty == false`, but stops at the first match.
    static func contains(root: URL, pathExtension: String, includeHidden: Bool = false,
                         where include: (URL) -> Bool) -> Bool {
        var found = false
        walk(root: root, pathExtension: pathExtension, includeHidden: includeHidden) { url, _ in
            found = include(url)
            return !found
        }
        return found
    }

    /// `body` returns false to stop.
    private static func walk(root: URL, pathExtension: String, includeHidden: Bool, _ body: (URL, Int64) -> Bool) {
        guard let path = strdup(root.path) else { return }
        defer { free(path) }
        var paths: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let tree = fts_open(&paths, FTS_PHYSICAL | FTS_COMFOLLOW | FTS_NOCHDIR, nil) else { return }
        defer { fts_close(tree) }
        let suffix = "." + pathExtension
        while let entry = fts_read(tree) {
            let item = entry.pointee
            let info = Int32(item.fts_info)
            guard info == FTS_D || info == FTS_F, let stat = item.fts_statp else { continue }
            let length = Int(item.fts_pathlen), nameLength = Int(item.fts_namelen)
            let name = item.fts_path + (length - nameLength)
            if !includeHidden, item.fts_level > 0, name.pointee == 0x2E || stat.pointee.st_flags & UInt32(UF_HIDDEN) != 0 {
                if info == FTS_D { fts_set(tree, entry, FTS_SKIP) }
                continue
            }
            guard info == FTS_F, item.fts_level > 0, nameLength > suffix.utf8.count,
                  strcmp(name + (nameLength - suffix.utf8.count), suffix) == 0 else { continue }
            let keepGoing = autoreleasepool {
                body(URL(fileURLWithPath: String(cString: item.fts_path), isDirectory: false), stat.pointee.st_size)
            }
            if !keepGoing { return }
        }
    }
}
