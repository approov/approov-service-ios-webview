import XCTest

@testable import ApproovServiceWebViewCore

final class ApproovWebViewJavaScriptBridgeTests: XCTestCase {
    func testScriptSourceInjectsHandlerAndEndpoints() throws {
        let protectedEndpoint = ApproovWebViewProtectedEndpoint(
            host: "api.example.com",
            pathPrefix: "/v1/private",
            excludedPathPrefixes: ["/v1/private/public-assets"]
        )
        let source = ApproovWebViewJavaScriptBridge.scriptSource(
            handlerName: "nativeBridge",
            protectedEndpoints: [protectedEndpoint],
            xhrBridgeEnabled: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let expectedEndpointJSON = try XCTUnwrap(
            String(
                data: encoder.encode([protectedEndpoint]),
                encoding: .utf8
            )
        )

        XCTAssertFalse(source.contains("__APPROOV_BRIDGE_HANDLER__"))
        XCTAssertFalse(source.contains("__APPROOV_PROTECTED_ENDPOINTS__"))
        XCTAssertTrue(source.contains("nativeBridge"))
        XCTAssertTrue(source.contains(expectedEndpointJSON))
    }

    func testScriptSourceIsStableForIdenticalConfiguration() {
        let protectedEndpoints = [
            ApproovWebViewProtectedEndpoint(
                host: "api.example.com",
                pathPrefix: "/v1/private",
                excludedPathPrefixes: ["/v1/private/public-assets"]
            )
        ]
        let expectedSource = ApproovWebViewJavaScriptBridge.scriptSource(
            handlerName: "nativeBridge",
            protectedEndpoints: protectedEndpoints,
            xhrBridgeEnabled: true
        )

        for _ in 0..<100 {
            XCTAssertEqual(
                ApproovWebViewJavaScriptBridge.scriptSource(
                    handlerName: "nativeBridge",
                    protectedEndpoints: protectedEndpoints,
                    xhrBridgeEnabled: true
                ),
                expectedSource
            )
        }
    }

    func testScriptSourceKeepsExpectedFeaturesEnabled() {
        let source = ApproovWebViewJavaScriptBridge.scriptSource(
            handlerName: "nativeBridge",
            protectedEndpoints: [],
            xhrBridgeEnabled: true
        )

        XCTAssertTrue(source.contains("window.__approovBridgeEnabled = true;"))
        XCTAssertTrue(source.contains("fetch: true"))
        XCTAssertTrue(source.contains("xhr: xhrBridgeEnabled"))
        XCTAssertTrue(source.contains("forms: formBridgeEnabled"))
        XCTAssertTrue(source.contains("cookieSync: true"))
        XCTAssertTrue(source.contains("simulatedNavigations: true"))
    }

    func testScriptSourceIncludesExcludedPathMatchingLogic() {
        let source = ApproovWebViewJavaScriptBridge.scriptSource(
            handlerName: "nativeBridge",
            protectedEndpoints: [],
            xhrBridgeEnabled: true
        )

        XCTAssertTrue(source.contains("entry.excludedPathPrefixes"))
        XCTAssertTrue(source.contains("matchesPathPrefix(pathname, canonicalPath(excludedPathPrefix))"))
    }

    func testScriptSourceIncludesUnprotectedRequestDiagnosticLogging() {
        let source = ApproovWebViewJavaScriptBridge.scriptSource(
            handlerName: "nativeBridge",
            protectedEndpoints: [],
            xhrBridgeEnabled: true
        )

        XCTAssertTrue(source.contains("kind: \"diagnostic\""))
        XCTAssertTrue(source.contains("event: \"unprotected-request-bypass\""))
        XCTAssertTrue(source.contains("logUnprotectedRequestBypass(\"fetch\", bypassURL)"))
        XCTAssertTrue(source.contains("logUnprotectedRequestBypass(\"xhr\", resolvedURL)"))
        XCTAssertTrue(source.contains("logUnprotectedRequestBypass(\"form\", actionURL)"))
    }

    func testScriptSourceKeepsNativeXMLHttpRequestSurfaceForUnprotectedTraffic() {
        let source = ApproovWebViewJavaScriptBridge.scriptSource(
            handlerName: "nativeBridge",
            protectedEndpoints: [],
            xhrBridgeEnabled: true
        )

        XCTAssertTrue(source.contains("function ApproovXMLHttpRequest()"))
        // A subclass keeps its prototype. A plain instance is the native object.
        XCTAssertTrue(source.contains("Reflect.construct(OriginalXMLHttpRequest, [], new.target)"))
        XCTAssertTrue(source.contains(": new OriginalXMLHttpRequest();"))
        XCTAssertTrue(source.contains("window.XMLHttpRequest.prototype = OriginalXMLHttpRequest.prototype;"))
        XCTAssertTrue(source.contains("if (!protectedState.active) {"))
    }

    func testScriptSourceCanDisableXMLHttpRequestBridgeInstallation() {
        let source = ApproovWebViewJavaScriptBridge.scriptSource(
            handlerName: "nativeBridge",
            protectedEndpoints: [],
            xhrBridgeEnabled: false
        )

        XCTAssertTrue(source.contains("const xhrBridgeEnabled = false;"))
        XCTAssertTrue(source.contains("if (xhrBridgeEnabled) {"))
        XCTAssertTrue(source.contains("xhr: xhrBridgeEnabled"))
    }

    func testDiagnosticsFollowTheDebugSetting() {
        let quiet = ApproovWebViewJavaScriptBridge.scriptSource(
            handlerName: "nativeBridge", protectedEndpoints: [], xhrBridgeEnabled: true)
        XCTAssertTrue(quiet.contains("const diagnosticsEnabled = false;"))
        XCTAssertTrue(quiet.contains("if (!diagnosticsEnabled) return;"))
        let verbose = ApproovWebViewJavaScriptBridge.scriptSource(
            handlerName: "nativeBridge", protectedEndpoints: [], xhrBridgeEnabled: true, diagnosticsEnabled: true)
        XCTAssertTrue(verbose.contains("const diagnosticsEnabled = true;"))
    }
}
