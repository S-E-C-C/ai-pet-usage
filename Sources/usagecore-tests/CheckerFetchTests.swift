import Foundation
@testable import UsageCore

// CheckerFetch: the session, body cap and file cap shared by the OpenRouter, Cursor and Grok
// checkers. Offline only: bodies are read from file:// URLs, never the network.
final class CheckerFetchTests: XCTestCase {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("checker-fetch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testSessionIsEphemeralCookielessUncachedAndRefusesRedirects() {
        let session = CheckerFetch.makeSession()
        let c = session.configuration
        XCTAssertEqual(c.timeoutIntervalForRequest, 15)
        XCTAssertEqual(c.timeoutIntervalForResource, 30)
        XCTAssertFalse(c.httpShouldSetCookies)
        XCTAssertEqual(c.httpCookieAcceptPolicy, .never)
        XCTAssertNil(c.urlCache)
        XCTAssertEqual(c.requestCachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
        guard let refuser = session.delegate as? RedirectRefuser else {
            XCTAssertTrue(false, "delegate must be RedirectRefuser"); return
        }
        let url = URL(string: "https://openrouter.ai/api/v1/credits")!
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                       headerFields: ["Location": "https://evil.example/"])!
        var request = URLRequest(url: URL(string: "https://evil.example/")!)
        request.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        let sem = DispatchSemaphore(value: 0)
        var decided: URLRequest? = request
        Task {
            decided = await refuser.urlSession(session, task: session.dataTask(with: url),
                                               willPerformHTTPRedirection: response, newRequest: request)
            sem.signal()
        }
        sem.wait()
        XCTAssertNil(decided, "every redirect is refused")
        session.invalidateAndCancel()
    }

    func testBodyCapRejectsAboveLimitAndKeepsExactLimit() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("body.json")
        try Data(repeating: 0x61, count: 10).write(to: file)
        let session = CheckerFetch.makeSession()
        defer { session.invalidateAndCancel() }
        func read(max: Int) -> Data?? {
            let sem = DispatchSemaphore(value: 0)
            var out: Data?? = .none
            Task {
                do {
                    let (bytes, _) = try await session.bytes(from: file)
                    out = .some(try await CheckerFetch.body(bytes, maxBytes: max, reserve: 4))
                } catch { out = .none }
                sem.signal()
            }
            sem.wait()
            return out
        }
        XCTAssertEqual(read(max: 10) ?? nil, Data(repeating: 0x61, count: 10), "exactly at the cap is kept")
        XCTAssertEqual(read(max: 100) ?? nil, Data(repeating: 0x61, count: 10))
        guard case .some(.none) = read(max: 9) else { XCTAssertTrue(false, "one byte over the cap → nil"); return }
        try Data().write(to: file)
        XCTAssertEqual(read(max: 0) ?? nil, Data(), "empty body under a zero cap")
    }

    func testCappedFileRejectsMissingDirectoryAndOversized() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("auth.json")
        try Data("{\"k\":1}".utf8).write(to: file)   // 7 bytes
        XCTAssertEqual(CheckerFetch.cappedFile(file, maxBytes: 7), Data("{\"k\":1}".utf8), "exactly at the cap")
        XCTAssertNil(CheckerFetch.cappedFile(file, maxBytes: 6), "one byte over")
        XCTAssertNil(CheckerFetch.cappedFile(dir, maxBytes: 1_000), "directory is not a regular file")
        XCTAssertNil(CheckerFetch.cappedFile(dir.appendingPathComponent("missing.json"), maxBytes: 1_000))
        let empty = dir.appendingPathComponent("empty.json")
        try Data().write(to: empty)
        // FileHandle.read(upToCount:) returns nil at EOF, so an empty file reads as nil — the same
        // as the inline reads this helper replaced (callers map it to no key / unreadable).
        XCTAssertNil(CheckerFetch.cappedFile(empty, maxBytes: 100), "empty file → nil, as before")
    }
}
