import ApproovURLSessionPackage
import Foundation
import XCTest

@testable import ApproovServiceWebView
@testable import ApproovServiceWebViewCore

/// The WebView request hook must survive a replaced service mutator, and
/// `mutateRequest` must reach only requests tagged with a WebView scope.
final class ApproovWebViewServiceMutatorTests: XCTestCase {
    private func configuration() -> ApproovWebViewConfiguration {
        ApproovWebViewConfiguration(
            approovConfig: "fixture",
            protectedEndpoints: [.init(host: "api.example.com", pathPrefix: "/")],
            allowedOrigins: ["https://shop.example.com"],
            mutateRequest: { request in
                var request = request
                request.setValue("synthetic-key", forHTTPHeaderField: "Api-Key")
                request.addValue("once", forHTTPHeaderField: "X-Applied")
                return request
            })
    }

    func testMutateRequestRunsOncePerSigningPass() {
        let previous = ApproovService.getServiceMutator()
        ApproovWebViewServiceMutator.installOrUpdateScope(scopeID: "once-fixture", configuration: configuration())
        defer {
            ApproovWebViewServiceMutator.removeScope("once-fixture")
            ApproovService.setServiceMutator(previous)
        }
        var request = URLRequest(url: URL(string: "https://api.example.com/data")!)
        ApproovWebViewServiceMutator.setWebViewScope("once-fixture", on: &request)

        // Two wrappers in one chain apply the mutation twice without the marker.
        let first = ApproovWebViewServiceMutator.applyScopedMutation(to: request)
        let second = ApproovWebViewServiceMutator.applyScopedMutation(to: first)
        XCTAssertEqual(second.value(forHTTPHeaderField: "X-Applied"), "once")

        // The next hop is signed again, so the mutation applies again, once.
        var nextHop = second
        nextHop.setValue(nil, forHTTPHeaderField: "X-Applied")
        ApproovWebViewServiceMutator.clearAlreadySigned(&nextHop)
        let third = ApproovWebViewServiceMutator.applyScopedMutation(to: nextHop)
        XCTAssertEqual(third.value(forHTTPHeaderField: "X-Applied"), "once")
    }

    func testHookIsReinstalledAfterTheMutatorIsReplaced() {
        let previous = ApproovService.getServiceMutator()
        ApproovWebViewServiceMutator.installOrUpdateScope(scopeID: "reinstall-fixture", configuration: configuration())
        defer {
            ApproovWebViewServiceMutator.removeScope("reinstall-fixture")
            ApproovService.setServiceMutator(previous)
        }
        XCTAssertTrue(ApproovService.getServiceMutator() is ApproovWebViewServiceMutator)
        XCTAssertFalse(ApproovWebViewServiceMutator.reinstallIfReplaced())

        // ApproovService.initialize does the same reset as this call.
        ApproovService.setServiceMutator(nil)
        XCTAssertFalse(ApproovService.getServiceMutator() is ApproovWebViewServiceMutator)

        XCTAssertTrue(ApproovWebViewServiceMutator.reinstallIfReplaced())
        XCTAssertTrue(ApproovService.getServiceMutator() is ApproovWebViewServiceMutator)
    }

    func testMutateRequestAppliesOnlyToScopedRequests() {
        let previous = ApproovService.getServiceMutator()
        ApproovWebViewServiceMutator.installOrUpdateScope(scopeID: "mutation-fixture", configuration: configuration())
        defer {
            ApproovWebViewServiceMutator.removeScope("mutation-fixture")
            ApproovService.setServiceMutator(previous)
        }
        let plain = URLRequest(url: URL(string: "https://api.example.com/data")!)
        XCTAssertNil(
            ApproovWebViewServiceMutator.applyScopedMutation(to: plain).value(forHTTPHeaderField: "Api-Key"))

        var scoped = plain
        ApproovWebViewServiceMutator.setWebViewScope("mutation-fixture", on: &scoped)
        XCTAssertEqual(
            ApproovWebViewServiceMutator.applyScopedMutation(to: scoped).value(forHTTPHeaderField: "Api-Key"),
            "synthetic-key")

        ApproovWebViewServiceMutator.removeScope("mutation-fixture")
        XCTAssertNil(
            ApproovWebViewServiceMutator.applyScopedMutation(to: scoped).value(forHTTPHeaderField: "Api-Key"))
    }
}
