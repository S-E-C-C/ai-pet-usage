import AppKit
import Darwin
import Foundation

/// S1 efficiency scenario: emit `phys_footprint` after startup settle (Activity Monitor «Memory»).
enum S1FootprintReporter {
    static func physFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.phys_footprint : 0
    }

    /// Env: `AIPET_S1_FOOTPRINT=1`, optional `AIPET_S1_FOOTPRINT_OUT`, `AIPET_S1_SETTLE_SEC` (default 8),
    /// `AIPET_S1_EXIT=1` to quit after write (harness).
    static func scheduleAfterInitialRefresh() {
        guard ProcessInfo.processInfo.environment["AIPET_S1_FOOTPRINT"] == "1" else { return }
        let outPath = ProcessInfo.processInfo.environment["AIPET_S1_FOOTPRINT_OUT"]
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("aipet-s1-footprint.json").path
        let outURL = URL(fileURLWithPath: outPath)
        let settle = Double(ProcessInfo.processInfo.environment["AIPET_S1_SETTLE_SEC"] ?? "8") ?? 8
        let exitAfter = ProcessInfo.processInfo.environment["AIPET_S1_EXIT"] == "1"
        Task { @MainActor in
            let ns = UInt64(max(0, settle) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            let bytes = physFootprintBytes()
            let mb = Double(bytes) / 1_048_576.0
            #if DEBUG
            let buildConfig = "debug"
            #else
            let buildConfig = "release"
            #endif
            let payload: [String: Any] = [
                "scenario": "S1",
                "build_config": buildConfig,
                "binary_path": Bundle.main.executablePath ?? "",
                "phys_footprint_bytes": bytes,
                "phys_footprint_mb": mb,
                "app_mode": "see settings.json",
                "settle_sec": settle,
                "generated_at": ISO8601DateFormatter().string(from: Date()),
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: outURL, options: .atomic)
                FileHandle.standardError.write(Data("S1_FOOTPRINT wrote \(outURL.path) mb=\(String(format: "%.1f", mb))\n".utf8))
            }
            if exitAfter { NSApp.terminate(nil) }
        }
    }
}