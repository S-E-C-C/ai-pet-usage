import Foundation
import Darwin

/// #64 P5:durability syscall seam(internal、per-instance、不可變)。tests 以 `@testable` 經
/// internal init 注入失敗排程;production 只走 `.production`(public init 不暴露此參數,
/// 無全域可變狀態 → 平行測試不互染,production 代碼無法換掉 barrier;owner DP-3)。
/// 三槽 = P1/P2 barrier 的三個 syscalls;回傳值語義同 POSIX(0 成功、-1 失敗)。
struct DurabilityOps {
    var syncFile: (Int32) -> Int32
    var statFile: (Int32, UnsafeMutablePointer<stat>) -> Int32
    var renameFile: (String, String) -> Int32
    var syncDirectory: (String) -> Int32

    /// Darwin production 實作。syncFile = F_FULLFSYNC(application 所選的最強平台持久化屏障;
    /// Apple 文件亦標明其為 best-effort——本檔一律以「durable commit = 此屏障成功」為 commit
    /// boundary,不宣稱絕對斷電保證)。任何失敗(含 ENOTSUP/EINVAL)= mutation failed,
    /// 絕不降級 fsync、絕不 transparent downgrade(owner DP-1 hard-fail)。
    /// syncDirectory = 開啟目錄 fd + fsync(rename metadata 層級;owner 裁定 dir 不要求 FULLFSYNC)。
    static let production = DurabilityOps(
        syncFile: { fd in fcntl(fd, F_FULLFSYNC) },
        statFile: { fd, st in fstat(fd, st) },
        renameFile: { src, dst in Darwin.rename(src, dst) },
        syncDirectory: { path in
            let dirfd = open(path, O_RDONLY)
            guard dirfd >= 0 else { return -1 }
            let r = fsync(dirfd)
            close(dirfd)
            return r
        }
    )

    /// Replaces a small file. When this returns the new contents are on disk. If only the last step failed, they are
    /// already visible but could be lost in a power cut.
    func replace(_ file: URL, with data: Data) throws {
        let new = file.appendingPathExtension("tmp")
        let folder = file.deletingLastPathComponent()
        try AppPaths.ensureDirectory(folder)
        unlink(new.path)   // left by a crash
        let fd = open(new.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw LedgerJournal.lastError() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            guard syncFile(fd) == 0, renameFile(new.path, file.path) == 0 else { throw LedgerJournal.lastError() }
        } catch {
            unlink(new.path)
            throw error
        }
        guard syncDirectory(folder.path) == 0 else { throw LedgerJournal.lastError() }
    }
}
