import Foundation
import XCTest

@testable import ApproovServiceWebView
@testable import ApproovServiceWebViewCore

@MainActor private final class FixtureCookieStore: ApproovWebViewCookieStoreAdapter {
    func allCookies() async -> [HTTPCookie] { [] }
    func setCookie(_ cookie: HTTPCookie) async {}
    func deleteCookie(_ cookie: HTTPCookie) async {}
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private var peak = 0
    func enter() {
        lock.lock()
        active += 1
        peak = max(peak, active)
        lock.unlock()
    }
    func leave() {
        lock.lock()
        active -= 1
        lock.unlock()
    }
    var highest: Int {
        lock.lock()
        defer { lock.unlock() }
        return peak
    }
}

/// Requests above the concurrency limit wait. Requests above the queue bound fail.
@MainActor final class ApproovWebViewRequestQueueTests: XCTestCase {
    private var context: ApproovWebViewRequestContext {
        ApproovWebViewRequestContext(
            frameURL: URL(string: "https://page.example.com/start")!,
            frameOrigin: "https://page.example.com", mainDocumentURL: URL(string: "https://page.example.com/")!,
            isMainFrame: true)
    }

    private func executor(concurrent: Int, queued: Int, counter: Counter) throws -> ApproovWebViewRequestExecutor {
        let config = ApproovWebViewConfiguration(
            approovConfig: "fixture", protectedEndpoints: [.init(host: "page.example.com", pathPrefix: "/api")],
            allowedOrigins: ["https://page.example.com"], maximumConcurrentRequests: concurrent,
            maximumQueuedRequests: queued)
        return try ApproovWebViewRequestExecutor(
            configuration: config, cookieBridge: ApproovWebViewCookieBridge(storeAdapter: FixtureCookieStore()),
            testTransport: .init(
                bootstrap: {},
                signer: { request in
                    var request = request
                    request.setValue("synthetic", forHTTPHeaderField: "approov-token")
                    return request
                },
                send: { request in
                    counter.enter()
                    defer { counter.leave() }
                    try await Task.sleep(nanoseconds: 200_000_000)
                    return (
                        Data(),
                        HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!, nil
                    )
                }))
    }

    private func request() throws -> ApproovWebViewProxyRequest {
        let payload: [String: Any] = [
            "url": "https://page.example.com/api/data", "method": "GET", "headers": [String: String](),
            "responseHandling": "response", "requestSource": "fetch", "credentials": "omit",
        ]
        return try JSONDecoder().decode(
            ApproovWebViewProxyRequest.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private func run(_ count: Int, on executor: ApproovWebViewRequestExecutor) async throws -> [Bool] {
        let request = try request()
        let context = self.context
        return await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<count {
                group.addTask {
                    do {
                        _ = try await executor.execute(request, context: context)
                        return true
                    } catch { return false }
                }
            }
            var results: [Bool] = []
            for await result in group { results.append(result) }
            return results
        }
    }

    func testBurstAboveTheLimitWaitsInsteadOfFailing() async throws {
        let counter = Counter()
        let results = try await run(24, on: executor(concurrent: 4, queued: 64, counter: counter))
        XCTAssertEqual(results.filter { $0 }.count, 24)
        XCTAssertEqual(counter.highest, 4, "The transport must never exceed the concurrency limit")
    }

    func testRequestsAboveTheQueueBoundAreRejected() async throws {
        let counter = Counter()
        let results = try await run(6, on: executor(concurrent: 2, queued: 2, counter: counter))
        XCTAssertEqual(results.filter { $0 }.count, 4)
        XCTAssertEqual(results.filter { !$0 }.count, 2)
    }

    func testCancelledWaiterLeavesTheQueue() async throws {
        let counter = Counter()
        let executor = try executor(concurrent: 1, queued: 4, counter: counter)
        let request = try request()
        let context = self.context
        let first = Task { _ = try await executor.execute(request, context: context) }
        try await Task.sleep(nanoseconds: 30_000_000)
        let waiting = Task { _ = try await executor.execute(request, context: context) }
        try await Task.sleep(nanoseconds: 30_000_000)
        waiting.cancel()
        do {
            try await waiting.value
            XCTFail("A cancelled waiter must not run")
        } catch { XCTAssertTrue(error is CancellationError) }
        try await first.value
        // The slot is free again: a new request runs alone.
        _ = try await executor.execute(request, context: context)
        XCTAssertEqual(counter.highest, 1)
    }
}
