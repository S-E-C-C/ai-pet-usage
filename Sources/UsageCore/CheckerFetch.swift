import Foundation

/// Network and file pieces shared by the opt-in quota checkers in the app (OpenRouter, Cursor, Grok).
public enum CheckerFetch {
    /// Ephemeral (memory only), no cookies, no cache, and every redirect refused: following one
    /// would carry the Authorization header to another host.
    public static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: config, delegate: RedirectRefuser(), delegateQueue: nil)
    }

    /// Reads the body while downloading and cancels the task as soon as it exceeds `maxBytes`
    /// (nil), so an oversized reply is never buffered whole.
    public static func body(_ bytes: URLSession.AsyncBytes, maxBytes: Int, reserve: Int) async throws -> Data? {
        var data = Data()
        data.reserveCapacity(reserve)
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxBytes {
                bytes.task.cancel()
                return nil
            }
        }
        return data
    }

    /// Capped read of a regular file: reads at most `maxBytes + 1` bytes, so a file that grows
    /// between stat and read cannot get past the cap. nil = not a regular file, unreadable or too big.
    public static func cappedFile(_ url: URL, maxBytes: Int) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
              values.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes + 1), data.count <= maxBytes else { return nil }
        return data
    }
}

/// Session delegate callbacks are not on the MainActor, hence a separate class.
final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
