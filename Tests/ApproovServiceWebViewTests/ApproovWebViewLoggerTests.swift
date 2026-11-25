import XCTest

@testable import ApproovServiceWebView
@testable import ApproovServiceWebViewCore

final class ApproovWebViewLoggerTests: XCTestCase {
    func testBrowserOnlyURLsDoNotPutEmbeddedDataIntoLogs() {
        for raw in [
            "data:application/json,synthetic-secret", "file:///private/synthetic-secret", "javascript:synthetic-secret",
        ] {
            XCTAssertEqual(ApproovWebViewLogger.redactedURLForLog(raw), "<non-http-url>")
        }
    }

    func testHTTPDiagnosticsRemoveCredentialsQueryAndFragment() {
        XCTAssertEqual(
            ApproovWebViewLogger.redactedURLForLog(
                "https://user:password@example.com/api?session=synthetic#fragment"), "https://example.com/api")
    }

    @MainActor
    func testErrorKindNamesTheFailureWithoutItsPayload() {
        XCTAssertEqual(ApproovWebViewCoordinator.errorKind(URLError(.timedOut)), "NSURLErrorDomain -1001")
        XCTAssertEqual(
            ApproovWebViewCoordinator.errorKind(ApproovWebViewBrowserPolicyError.corsRejected),
            "ApproovWebViewBrowserPolicyError.corsRejected")
        XCTAssertEqual(
            ApproovWebViewCoordinator.errorKind(ApproovWebViewInitializationError.existingServiceRequired),
            "ApproovWebViewInitializationError.existingServiceRequired")
        let raw = "https://user:password@example.com/path?session=synthetic"
        let described = ApproovWebViewCoordinator.errorLogDescription(ApproovWebViewBridgeError.invalidURL(raw))
        XCTAssertTrue(described.hasSuffix("[ApproovWebViewBridgeError.invalidURL]"))
        for secret in ["password", "synthetic", "example.com"] { XCTAssertFalse(described.contains(secret)) }
    }
}
