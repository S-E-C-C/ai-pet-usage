import Foundation
import Darwin

/// Extended-ACL checks for the widget's shared mirror (`SharedMirrorGate`).
enum ExtendedACL {
    /// 清除 fd 所指檔的擴充 ACL(fchmod 不清 ACL;繼承的 allow/deny ACL 會讓 0600/0700
    /// 名不副實)。清完驗證確實無擴充 ACL;清不掉 → false(呼叫端中止)。
    /// FS 不支援 ACL(ENOTSUP)視為「本就沒有」→ true。
    static func clearExtendedACL(_ fd: Int32) -> Bool {
        guard let empty = acl_init(0) else { return false }
        defer { acl_free(UnsafeMutableRawPointer(empty)) }
        if acl_set_fd_np(fd, empty, ACL_TYPE_EXTENDED) != 0 {
            // 只有「FS 不支援 ACL」才視為「本就無 ACL、OK」。acl_set_fd_np(3) 記載
            // 不支援時回 EOPNOTSUPP(Darwin 上 102);ENOTSUP(45)是不同值,兩者都接受
            // 以求可攜(grok code-r13 #1 實測 45≠102,原本只認 ENOTSUP 會讓不支援 ACL 的
            // 磁碟區安裝失敗)。EINVAL 等其他 errno 是真失敗 → fail-closed。
            return errno == EOPNOTSUPP || errno == ENOTSUP
        }
        // 驗證:必須「確實沒有 extended ACL」。acl_get 回非 nil = 還有 ACL → 失敗;
        // 回 nil 也必須是 errno==ENOENT(無此 ACL);其他 errno = 讀取出錯 → 失敗(不 fail-open)。
        errno = 0
        if let remaining = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) {
            defer { acl_free(UnsafeMutableRawPointer(remaining)) }
            return !extendedACLHasEntries(remaining)
        }
        return errno == ENOENT
    }

    /// acl_get_fd_np 回 nil 時,errno 是否代表「本就沒有可查的擴充 ACL」(而非查詢失敗)。
    /// 三種良性:ENOENT(此檔無 ACL)、EOPNOTSUPP/ENOTSUP(FS 根本不支援 ACL —— 與
    /// clearExtendedACL 的 set 端「不支援即無 ACL」同一套)。其餘(EACCES/EINVAL/EBADF…)=
    /// 真查詢失敗 → 呼叫端須 fail closed。此分類歷經 r12b/r13/r15/r16 逐輪修補,抽成純函式集中
    /// 釘死:codex code-r16 #1 —— EOPNOTSUPP 被當失敗會讓不支援 ACL 的磁碟區每次都重寫、破壞冪等。
    static func aclAbsentErrno(_ e: Int32) -> Bool {
        return e == ENOENT || e == EOPNOTSUPP || e == ENOTSUP
    }

    /// True when the ACL has at least one ACE (`acl_get_entry` succeeds for `ACL_FIRST_ENTRY`).
    private static func extendedACLHasEntries(_ acl: acl_t) -> Bool {
        var entry: acl_entry_t?
        return acl_get_entry(acl, 0, &entry) == 0 // ACL_FIRST_ENTRY
    }

    /// True when there is no **effective** extended ACL (zero entries). macOS may leave an empty
    /// extended ACL object after `acl_set_fd_np` with `acl_init(0)`; that must not block hardened paths.
    /// Query failures → false (fail closed).
    static func fdHasNoEffectiveExtendedACL(_ fd: Int32) -> Bool {
        errno = 0
        if let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) {
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            return !extendedACLHasEntries(acl)
        }
        return aclAbsentErrno(errno)
    }
}
