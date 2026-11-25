import XCTest

@testable import ApproovServiceWebView
@testable import ApproovServiceWebViewCore

final class ApproovWebViewURLPolicyTests: XCTestCase {
    func testDefaultAndNonDefaultPortsAreDistinct() {
        let standard = ApproovWebViewProtectedEndpoint(host: "api.example.com", pathPrefix: "/")
        let alternate = ApproovWebViewProtectedEndpoint(host: "api.example.com", pathPrefix: "/", port: 8443)
        XCTAssertTrue(standard.matches(URL(string: "https://api.example.com:443/data")!))
        XCTAssertFalse(standard.matches(URL(string: "https://api.example.com:8443/data")!))
        XCTAssertTrue(alternate.matches(URL(string: "https://api.example.com:8443/data")!))
        XCTAssertFalse(alternate.matches(URL(string: "https://api.example.com/data")!))
    }

    func testEncodedUnreservedExclusionMatchesBrowserPolicy() {
        let endpoint = ApproovWebViewProtectedEndpoint(
            host: "shop.example.com", pathPrefix: "/",
            excludedPathPrefixes: ["/lh/statics", "/cdn-cgi"])
        for path in ["/lh/statics/a", "/lh/%73tatics/a", "/cdn%2dcgi/a"] {
            XCTAssertFalse(endpoint.matches(URL(string: "https://shop.example.com" + path)!))
        }
        XCTAssertTrue(endpoint.matches(URL(string: "https://shop.example.com/api/%7euser")!))
    }

    func testAmbiguousPathsAreRejectedNatively() {
        let endpoint = ApproovWebViewProtectedEndpoint(host: "api.example.com", pathPrefix: "/private/")
        for path in ["/private%2fdata", "/private/%5cdata", "/private/%2e%2e/public", "/private/../public"] {
            XCTAssertFalse(endpoint.matches(URL(string: "https://api.example.com" + path)!))
        }
        XCTAssertTrue(endpoint.matches(URL(string: "https://api.example.com/private/data")!))
    }

    func testURLAssociatedErrorsDoNotDiscloseSensitiveParameters() {
        let raw = "https://user:password@example.com/path?session=synthetic#fragment"
        for error in [ApproovWebViewBridgeError.invalidURL(raw), .unsupportedScheme(raw), .requestNotProtected(raw)] {
            for secret in ["password", "synthetic", "fragment", "session="] {
                XCTAssertFalse(error.localizedDescription.contains(secret))
            }
        }
    }

    func testNonASCIIPrefixMatchesItsEncodedPath() {
        let endpoint = ApproovWebViewProtectedEndpoint(host: "api.example.com", pathPrefix: "/café")
        XCTAssertEqual(endpoint.pathPrefix, "/caf%C3%A9")
        XCTAssertTrue(endpoint.hasMatchablePaths)
        XCTAssertTrue(endpoint.matches(URL(string: "https://api.example.com/caf%C3%A9/menu")!))
        XCTAssertTrue(endpoint.matches(URL(string: "https://api.example.com/caf%c3%a9")!))
        XCTAssertFalse(endpoint.matches(URL(string: "https://api.example.com/cafe/menu")!))
    }

    func testPrefixesThatCannotMatchAreReported() {
        for prefix in ["/api/../v1", "/a%2Fb", "/a%5Cb", "/api?x=1", "/api#part", "/bad%zz", "/api/*"] {
            XCTAssertFalse(
                ApproovWebViewProtectedEndpoint(host: "api.example.com", pathPrefix: prefix).hasMatchablePaths, prefix)
            XCTAssertFalse(
                ApproovWebViewProtectedEndpoint(
                    host: "api.example.com", pathPrefix: "/", excludedPathPrefixes: [prefix]
                ).hasMatchablePaths, prefix)
        }
        for prefix in ["/", "/api", "api/v1/", "/my path", "/%7Euser"] {
            XCTAssertTrue(
                ApproovWebViewProtectedEndpoint(host: "api.example.com", pathPrefix: prefix).hasMatchablePaths, prefix)
        }
    }
}
