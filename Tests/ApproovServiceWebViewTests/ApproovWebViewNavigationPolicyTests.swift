import Foundation
import XCTest

@testable import ApproovServiceWebView
@testable import ApproovServiceWebViewCore

@MainActor private final class FixtureCookieStore: ApproovWebViewCookieStoreAdapter {
    func allCookies() async -> [HTTPCookie] { [] }
    func setCookie(_ cookie: HTTPCookie) async {}
    func deleteCookie(_ cookie: HTTPCookie) async {}
}

private final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [URLRequest] = []
    func add(_ request: URLRequest) {
        lock.lock()
        items.append(request)
        lock.unlock()
    }
    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

/// Navigation mode skips CORS, so it is limited to what an HTML form can send.
@MainActor final class ApproovWebViewNavigationPolicyTests: XCTestCase {
    private var context: ApproovWebViewRequestContext {
        ApproovWebViewRequestContext(
            frameURL: URL(string: "https://page.example.com/start")!,
            frameOrigin: "https://page.example.com", mainDocumentURL: URL(string: "https://page.example.com/")!,
            isMainFrame: true)
    }

    private func decode(_ payload: [String: Any]) throws -> ApproovWebViewProxyRequest {
        try JSONDecoder().decode(
            ApproovWebViewProxyRequest.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private func executor(
        endpoints: [ApproovWebViewProtectedEndpoint],
        send: @escaping (URLRequest) async throws -> (Data, URLResponse, URLRequest?)
    ) throws -> ApproovWebViewRequestExecutor {
        let config = ApproovWebViewConfiguration(
            approovConfig: "fixture", protectedEndpoints: endpoints, allowedOrigins: ["https://page.example.com"])
        return try ApproovWebViewRequestExecutor(
            configuration: config, cookieBridge: ApproovWebViewCookieBridge(storeAdapter: FixtureCookieStore()),
            testTransport: .init(
                bootstrap: {},
                signer: { request in
                    var request = request
                    request.setValue("synthetic", forHTTPHeaderField: "approov-token")
                    return request
                }, send: send))
    }

    private func navigation(
        url: String, method: String, headers: [String: String], source: String = "form"
    ) throws -> ApproovWebViewProxyRequest {
        var payload: [String: Any] = [
            "url": url, "method": method, "headers": headers,
            "responseHandling": "navigation", "requestSource": source, "mode": "navigate", "credentials": "include",
        ]
        if method != "GET" { payload["bodyBase64"] = Data("a=1".utf8).base64EncodedString() }
        return try decode(payload)
    }

    func testNavigationRejectsRequestsAFormCannotSend() async throws {
        let log = RequestLog()
        let executor = try executor(endpoints: [.init(host: "api.example.com", pathPrefix: "/")]) { request in
            log.add(request)
            return (
                Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!,
                nil
            )
        }
        let rejected = [
            try navigation(
                url: "https://api.example.com/account", method: "DELETE",
                headers: ["Content-Type": "application/x-www-form-urlencoded"]),
            try navigation(
                url: "https://api.example.com/account", method: "POST", headers: ["Content-Type": "application/json"]),
            try navigation(
                url: "https://api.example.com/account", method: "POST",
                headers: ["Content-Type": "text/plain", "X-Requested-With": "XMLHttpRequest"]),
            try navigation(
                url: "https://api.example.com/account", method: "POST",
                headers: ["Content-Type": "text/plain"], source: "fetch"),
        ]
        for request in rejected {
            do {
                _ = try await executor.execute(request, context: context)
                XCTFail("Expected the navigation policy to reject \(request.method)")
            } catch {
                XCTAssertEqual(error as? ApproovWebViewBrowserPolicyError, .unsupportedPolicy)
            }
        }
        XCTAssertTrue(log.requests.isEmpty, "A rejected navigation must not reach the network")
    }

    func testFormNavigationStillRunsWithoutPreflight() async throws {
        let log = RequestLog()
        let executor = try executor(endpoints: [.init(host: "api.example.com", pathPrefix: "/")]) { request in
            log.add(request)
            return (
                Data("<html></html>".utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!, nil
            )
        }
        let request = try navigation(
            url: "https://api.example.com/checkout", method: "POST",
            headers: [
                "Accept": "text/html", "Content-Type": "application/x-www-form-urlencoded;charset=UTF-8",
            ])
        guard case .navigation = try await executor.execute(request, context: context) else {
            return XCTFail("Expected a simulated navigation")
        }
        XCTAssertEqual(log.requests.map(\.httpMethod), ["POST"])
    }

    func testRedirectOutsideTheRulesIsHandedToWebKit() async throws {
        let log = RequestLog()
        let destination = URL(string: "https://page.example.com/order/complete")!
        let executor = try executor(endpoints: [.init(host: "page.example.com", pathPrefix: "/api")]) { request in
            log.add(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 303, httpVersion: nil,
                headerFields: ["Location": destination.absoluteString])!
            return (Data(), response, URLRequest(url: destination))
        }
        let request = try navigation(
            url: "https://page.example.com/api/checkout", method: "POST",
            headers: ["Content-Type": "application/x-www-form-urlencoded"])
        guard case .browserNavigation(let handedOff) = try await executor.execute(request, context: context) else {
            return XCTFail("Expected WebKit to receive the redirect target")
        }
        XCTAssertEqual(handedOff.url, destination)
        XCTAssertNil(handedOff.value(forHTTPHeaderField: "approov-token"))
        XCTAssertNil(handedOff.value(forHTTPHeaderField: "Cookie"))
        XCTAssertEqual(log.requests.count, 1, "Native code must not follow the redirect itself")
    }

    func testRedirectThatKeepsTheBodyIsNotHandedOff() async throws {
        let destination = URL(string: "https://page.example.com/order/complete")!
        let executor = try executor(endpoints: [.init(host: "page.example.com", pathPrefix: "/api")]) { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 307, httpVersion: nil,
                headerFields: ["Location": destination.absoluteString])!
            var proposed = URLRequest(url: destination)
            proposed.httpMethod = "POST"
            proposed.httpBody = request.httpBody
            return (Data(), response, proposed)
        }
        let request = try navigation(
            url: "https://page.example.com/api/checkout", method: "POST",
            headers: ["Content-Type": "application/x-www-form-urlencoded"])
        do {
            _ = try await executor.execute(request, context: context)
            XCTFail("A preserved body must not leave the protected rules")
        } catch { XCTAssertEqual((error as? URLError)?.code, .unsupportedURL) }
    }

    func testFetchRedirectOutsideTheRulesStillFails() async throws {
        let destination = URL(string: "https://page.example.com/order/complete")!
        let executor = try executor(endpoints: [.init(host: "page.example.com", pathPrefix: "/api")]) { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 302, httpVersion: nil,
                headerFields: ["Location": destination.absoluteString])!
            return (Data(), response, URLRequest(url: destination))
        }
        let request = try decode([
            "url": "https://page.example.com/api/data", "method": "GET", "headers": [String: String](),
            "responseHandling": "response", "requestSource": "fetch", "credentials": "omit",
        ])
        do {
            _ = try await executor.execute(request, context: context)
            XCTFail("Only form navigation may leave the rules")
        } catch { XCTAssertEqual((error as? URLError)?.code, .unsupportedURL) }
    }

    func testRedirectThatKeepsTheBodyResendsTheOriginalBytes() async throws {
        let log = RequestLog()
        let body = Data("a=1&b=2".utf8)
        let next = URL(string: "https://page.example.com/api/next")!
        let executor = try executor(endpoints: [.init(host: "page.example.com", pathPrefix: "/api")]) { request in
            log.add(request)
            if request.url == next {
                return (
                    Data(),
                    HTTPURLResponse(url: next, statusCode: 200, httpVersion: nil, headerFields: [:])!, nil
                )
            }
            // Foundation proposes the preserved body as a stream, not as data.
            var proposed = URLRequest(url: next)
            proposed.httpMethod = "POST"
            proposed.httpBodyStream = InputStream(data: body)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 307, httpVersion: nil, headerFields: ["Location": next.absoluteString])!
            return (Data(), response, proposed)
        }
        let request = try decode([
            "url": "https://page.example.com/api/first", "method": "POST",
            "headers": ["Content-Type": "application/x-www-form-urlencoded"],
            "bodyBase64": body.base64EncodedString(),
            "responseHandling": "response", "requestSource": "fetch", "credentials": "omit",
        ])
        _ = try await executor.execute(request, context: context)
        let second = try XCTUnwrap(log.requests.last)
        XCTAssertEqual(log.requests.count, 2)
        XCTAssertEqual(second.httpMethod, "POST")
        XCTAssertEqual(second.httpBody, body)
        XCTAssertNil(second.httpBodyStream)
    }

    func testStatusTextIsTheStandardReasonPhrase() async throws {
        let executor = try executor(endpoints: [.init(host: "page.example.com", pathPrefix: "/api")]) { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!, nil)
        }
        let request = try decode([
            "url": "https://page.example.com/api/data", "method": "GET", "headers": [String: String](),
            "responseHandling": "response", "requestSource": "fetch", "credentials": "omit",
        ])
        guard case .response(let response) = try await executor.execute(request, context: context) else {
            return XCTFail("Expected a readable response")
        }
        XCTAssertEqual(response.statusText, "OK")
    }
}
