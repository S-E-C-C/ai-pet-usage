import Foundation
import CoreServices
import UsageCore

/// FSEvents 目錄樹監看:對 `dirs` 啟動一個 stream;僅當變更路徑屬於某個 provider
/// (`WatchPlan.providers`)才在 debounce 後以這些 provider 觸發 `onChange`。以「路徑白名單」過濾,可安全監看含我方寫入檔的目錄
/// (如 App Support 內的帳本/設定與 Claude 探針落地檔同目錄)而不會自我觸發 refresh。
///
/// 執行緒模型:stream / pending / plan / changed 一律 queue-confined;C callback 只透過 Unmanaged
/// 取回 self,不傳遞非 Sendable 物件。生命週期由持有者(AppModel)以 start/stop 管理。
final class FileWatcher {
    private let queue = DispatchQueue(label: "dev.aipetusage.filewatch")
    private var stream: FSEventStreamRef?     // queue-confined
    private var pending: DispatchWorkItem?    // queue-confined
    private var plan: WatchPlan?              // queue-confined
    private var changed: Set<String> = []     // queue-confined:debounce 期間累積的 provider
    private let debounce: TimeInterval
    private let onChange: @Sendable (Set<String>) -> Void

    init(debounce: TimeInterval = 1.0, onChange: @escaping @Sendable (Set<String>) -> Void) {
        self.debounce = debounce
        self.onChange = onChange
    }

    var isActive: Bool { queue.sync { stream != nil } }

    /// 以 `plan` 重啟監看(先停舊 stream)。計畫未變且監看中 → 不動。dirs 為空或建立失敗回 false。
    @discardableResult
    func start(_ plan: WatchPlan) -> Bool {
        queue.sync { stream != nil && plan == self.plan ? true : startLocked(plan) }
    }

    func stop() { queue.sync { stopLocked() } }

    deinit { queue.sync { stopLocked() } }

    // MARK: - queue-confined

    private func startLocked(_ plan: WatchPlan) -> Bool {
        stopLocked()
        guard !plan.dirs.isEmpty else { return false }
        self.plan = plan
        var context = FSEventStreamContext(version: 0,
                                           info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, eventPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = (unsafeBitCast(eventPaths, to: NSArray.self) as? [String]) ?? []
            watcher.handle(changedPaths: paths)
        }
        // FileEvents:回報「檔案層」路徑;否則 FSEvents 只給父目錄,精確檔案 trigger
        //   永遠不命中(provider 目錄前綴 trigger 仍可,但單獨的檔案更新會漏)。
        // UseCFTypes:eventPaths 以 CFArray<CFString> 交付,方便取回 [String] 做路徑白名單過濾。
        // IgnoreSelf:順帶忽略我方進程自身寫入(白名單已足夠,這是額外保險 + 降低喚醒次數)。
        let flags = UInt32(kFSEventStreamCreateFlagNoDefer
                           | kFSEventStreamCreateFlagIgnoreSelf
                           | kFSEventStreamCreateFlagUseCFTypes
                           | kFSEventStreamCreateFlagFileEvents)
        guard let s = FSEventStreamCreate(nil, callback, &context, plan.dirs as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                          0.5, flags) else { return false }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            return false
        }
        stream = s
        return true
    }

    private func stopLocked() {
        pending?.cancel()
        pending = nil
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    /// 已在 queue 上:變更屬於某些 provider 才 debounce 觸發。
    private func handle(changedPaths: [String]) {
        let hit = plan?.providers(changed: changedPaths) ?? []
        guard !hit.isEmpty else { return }
        changed.formUnion(hit)
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let providers = self.changed
            self.changed = []
            self.onChange(providers)
        }
        pending = work
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }
}
