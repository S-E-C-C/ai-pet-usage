import Foundation
@testable import UsageCore

/// 記錄式 ops:斷言呼叫順序 + 可注入單槽失敗;未注入時透傳 production 行為。
final class DurabilityOpsRecorder {
    var calls: [String] = []
    var failSyncFile = false
    /// 第 k 次 syncFile 呼叫起才失敗(nil = 不用;供「ingest 成功、sweep 失敗」類複合情境;#49)。
    var failSyncFileFrom: Int? = nil
    var failStatFile = false
    var failRename = false
    var failSyncDirectory = false
    /// 第 k 次 syncDirectory 呼叫起才失敗(nil = 不用;X1 confirm 會在 save 前多消耗一次
    /// directory barrier,需要「confirm 成功、其後 save 的 dir-sync 失敗」的分段情境)。
    var failSyncDirectoryFrom: Int? = nil

    var ops: DurabilityOps {
        DurabilityOps(
            syncFile: { fd in
                self.calls.append("syncFile")
                let nth = self.calls.filter { $0 == "syncFile" }.count
                if let from = self.failSyncFileFrom, nth >= from { return -1 }
                return self.failSyncFile ? -1 : DurabilityOps.production.syncFile(fd)
            },
            statFile: { fd, st in
                self.calls.append("statFile")
                return self.failStatFile ? -1 : DurabilityOps.production.statFile(fd, st)
            },
            renameFile: { src, dst in
                self.calls.append("rename")
                return self.failRename ? -1 : DurabilityOps.production.renameFile(src, dst)
            },
            syncDirectory: { path in
                self.calls.append("syncDirectory")
                let nth = self.calls.filter { $0 == "syncDirectory" }.count
                if let from = self.failSyncDirectoryFrom, nth >= from { return -1 }
                return self.failSyncDirectory ? -1 : DurabilityOps.production.syncDirectory(path)
            })
    }
}
