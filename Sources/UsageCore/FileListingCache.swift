import Foundation
import Darwin

/// The cache captures directory metadata and derives the listing in one walk so a concurrent change misses next time.
final class FileListingCache: @unchecked Sendable {
    private struct StatSnapshot {
        let mtime: timespec
        let ctime: timespec
        let device: dev_t
        let inode: ino_t
        let flags: UInt32
    }

    private struct DirectorySnapshot {
        let url: URL
        let stat: StatSnapshot
    }

    private struct FileSnapshot {
        let url: URL
        let size: Int64
        let stat: StatSnapshot
    }

    private struct Entry {
        let root: URL
        let dirs: [DirectorySnapshot]
        let files: [FileSnapshot]
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private let pathExtension: String
    private let includeHiddenFiles: Bool
    private let include: (URL) -> Bool
    private let coarseMtimeWindow: TimeInterval
    private let listing: (URL) -> (files: [(url: URL, size: Int64)], complete: Bool)
    typealias EnumeratorFactory = (URL, [URLResourceKey], @escaping (URL, Error) -> Bool) -> FileManager.DirectoryEnumerator?
    private let makeEnumerator: EnumeratorFactory
    private(set) var fullWalks = 0

    /// `listing` defaults to `JSONLScanner.listFiles` with this cache's extension and hidden-file setting; tests inject it for
    /// fallback cases. `makeEnumerator` defaults to `FileManager.enumerator(at:…)`; tests inject a nil-returning one, since
    /// FileManager does not return nil for a real directory.
    init(pathExtension: String, includeHiddenFiles: Bool, include: @escaping (URL) -> Bool,
         coarseMtimeWindow: TimeInterval = 2,
         listing: ((URL) -> (files: [(url: URL, size: Int64)], complete: Bool))? = nil,
         makeEnumerator: EnumeratorFactory? = nil) {
        self.pathExtension = pathExtension
        self.includeHiddenFiles = includeHiddenFiles
        self.include = include
        self.coarseMtimeWindow = coarseMtimeWindow
        self.listing = listing ?? { root in
            JSONLScanner.listFiles(root: root, pathExtension: pathExtension, includeHiddenFiles: includeHiddenFiles)
        }
        self.makeEnumerator = makeEnumerator ?? { root, keys, onError in
            FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: onError)
        }
    }

    func lookup(root: URL) -> (files: [(url: URL, size: Int64)], complete: Bool) {
        lock.lock()
        defer { lock.unlock() }

        let key = root.absoluteString
        if let entry = entries[key], entry.root == root, let hitFiles = hit(entry) {
            return (hitFiles.map { file in
                var url = file.url
                url.removeAllCachedResourceValues()
                return (url: url, size: file.size)
            }, true)
        }

        entries[key] = nil
        fullWalks += 1
        let captureStart = Date()
        var complete = true
        var noStore = false
        var fallback = false
        var dirs: [DirectorySnapshot] = []
        var files: [(url: URL, size: Int64)] = []
        var fileSnapshots: [FileSnapshot] = []

        guard let rootStat = lstat(root), isDirectory(rootStat) else {
            let listing = self.listing(root)
            return (listing.files.filter { include($0.url) }, listing.complete)
        }
        dirs.append(DirectorySnapshot(url: root, stat: snapshot(rootStat)))

        let propertyKeys: [URLResourceKey] = includeHiddenFiles
            ? [.fileSizeKey, .isRegularFileKey]
            : [.fileSizeKey, .isRegularFileKey, .isHiddenKey]
        guard let enumerator = makeEnumerator(root, propertyKeys, { _, _ in complete = false; return true }) else {
            // Same fallback as the other failure paths. `listing` reports complete == false when its own walk
            // fails, and this path returns before the store below, so nothing partial is ever cached.
            let listing = self.listing(root)
            return (listing.files.filter { include($0.url) }, listing.complete)
        }

        for case let url as URL in enumerator {
            let st = lstat(url)
            if !includeHiddenFiles {
                guard let st else {
                    fallback = true
                    break
                }
                if url.lastPathComponent.hasPrefix(".") {
                    if isDirectory(st) { enumerator.skipDescendants() }
                    continue
                }
                let hiddenValues = try? url.resourceValues(forKeys: [.isHiddenKey])
                let hidden = isHidden(st) || hiddenValues == nil || hiddenValues?.isHidden == true
                if hidden {
                    fallback = true
                    break
                }
            } else if st == nil {
                noStore = true
            }

            if let st, isDirectory(st) {
                dirs.append(DirectorySnapshot(url: url, stat: snapshot(st)))
            }
            guard url.pathExtension == pathExtension else { continue }
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]) else {
                complete = false
                continue
            }
            guard values.isRegularFile == true else { continue }
            let candidate = (url: url, size: Int64(values.fileSize ?? 0))
            if include(url) {
                files.append(candidate)
                if let st, isRegular(st) {
                    fileSnapshots.append(FileSnapshot(url: url, size: candidate.size, stat: snapshot(st)))
                } else {
                    noStore = true
                }
            }
        }

        if fallback {
            let listing = self.listing(root)
            return (listing.files.filter { include($0.url) }, listing.complete)
        }

        let cutoff = captureStart.timeIntervalSince1970 - coarseMtimeWindow
        let oldEnough = dirs.allSatisfy {
            let mtime = Double($0.stat.mtime.tv_sec) + Double($0.stat.mtime.tv_nsec) / 1e9
            let ctime = Double($0.stat.ctime.tv_sec) + Double($0.stat.ctime.tv_nsec) / 1e9
            return mtime < cutoff && ctime < cutoff
        }
        let localFilesystem = isLocalFilesystem(root)
        let sameDevice = localFilesystem.map { device in
            dirs.allSatisfy { $0.stat.device == device }
        } ?? false
        if complete && !noStore && oldEnough && sameDevice {
            entries[key] = Entry(root: root, dirs: dirs, files: fileSnapshots)
        }
        return (files, complete)
    }

    private func hit(_ entry: Entry) -> [(url: URL, size: Int64)]? {
        for dir in entry.dirs {
            guard let current = lstat(dir.url), isDirectory(current),
                  sameIdentity(current, dir.stat),
                  sameTime(current.st_mtimespec, dir.stat.mtime),
                  sameTime(current.st_ctimespec, dir.stat.ctime),
                  includeHiddenFiles || !isHidden(current) else { return nil }
        }
        var files: [(url: URL, size: Int64)] = []
        for file in entry.files {
            guard let current = lstat(file.url), isRegular(current),
                  sameIdentity(current, file.stat),
                  includeHiddenFiles || !isHidden(current) else { return nil }
            files.append((url: file.url, size: Int64(current.st_size)))
        }
        return files
    }

    private func lstat(_ url: URL) -> stat? {
        var result = stat()
        let status: Int32 = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.lstat(path, &result)
        }
        return status == 0 ? result : nil
    }

    private func isLocalFilesystem(_ root: URL) -> dev_t? {
        var fs = statfs()
        let status: Int32 = root.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return statfs(path, &fs)
        }
        guard status == 0, (fs.f_flags & UInt32(MNT_LOCAL)) != 0 else { return nil }
        guard let rootStat = lstat(root) else { return nil }
        return rootStat.st_dev
    }

    private func snapshot(_ st: stat) -> StatSnapshot {
        StatSnapshot(mtime: st.st_mtimespec, ctime: st.st_ctimespec, device: st.st_dev, inode: st.st_ino,
                     flags: st.st_flags)
    }

    private func sameIdentity(_ st: stat, _ saved: StatSnapshot) -> Bool {
        st.st_dev == saved.device && st.st_ino == saved.inode
    }

    private func sameTime(_ lhs: timespec, _ rhs: timespec) -> Bool {
        lhs.tv_sec == rhs.tv_sec && lhs.tv_nsec == rhs.tv_nsec
    }

    private func isDirectory(_ st: stat) -> Bool { (st.st_mode & S_IFMT) == S_IFDIR }
    private func isRegular(_ st: stat) -> Bool { (st.st_mode & S_IFMT) == S_IFREG }
    private func isHidden(_ st: stat) -> Bool { (st.st_flags & UInt32(UF_HIDDEN)) != 0 }
}
