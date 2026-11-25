import Approov
import ApproovURLSessionPackage
import Foundation

/// Composes the host app's existing `ApproovServiceMutator` with the WebView
/// package's allowlist and request-tagging rules.
///
/// Only requests marked as originating from this bridge are constrained by the
/// package allowlist. Other `ApproovURLSession` usage in the host app keeps
/// flowing through the previously-installed mutator.
final class ApproovWebViewServiceMutator: ApproovServiceMutator {
    private struct ScopePolicy {
        let protectedEndpoints: [ApproovWebViewProtectedEndpoint]
        let allowRequestsWithoutApproovToken: Bool
        let mutateRequest: @Sendable (URLRequest) -> URLRequest
        let logger: ApproovWebViewLogger
    }

    private static let requestScopeProperty = "ApproovWebViewBridge.ScopeID"
    private static let signedRequestProperty = "ApproovWebViewBridge.AlreadySigned"
    private static let mutatedRequestProperty = "ApproovWebViewBridge.Mutated"

    /// Resets the per-hop markers, so the next signing pass signs the request
    /// and applies the host mutation once.
    static func clearAlreadySigned(_ request: inout URLRequest) {
        let mutable = (request as NSURLRequest).mutableCopy() as! NSMutableURLRequest
        URLProtocol.removeProperty(forKey: signedRequestProperty, in: mutable)
        URLProtocol.removeProperty(forKey: mutatedRequestProperty, in: mutable)
        request = mutable as URLRequest
    }

    static func markAlreadySigned(_ request: inout URLRequest) {
        let mutable = (request as NSURLRequest).mutableCopy() as! NSMutableURLRequest
        URLProtocol.setProperty(true, forKey: signedRequestProperty, in: mutable)
        request = mutable as URLRequest
    }
    private static let stateQueue = DispatchQueue(
        label: "ApproovWebViewServiceMutator.state",
        qos: .userInitiated
    )
    private static var scopePolicies: [String: ScopePolicy] = [:]

    private let baseMutator: ApproovServiceMutator

    init(baseMutator: ApproovServiceMutator) {
        self.baseMutator = baseMutator
    }

    static func installOrUpdateScope(
        scopeID: String,
        configuration: ApproovWebViewConfiguration
    ) {
        let logger = ApproovWebViewLogger(configuration: configuration)
        stateQueue.sync {
            scopePolicies[scopeID] = ScopePolicy(
                protectedEndpoints: configuration.protectedEndpoints,
                allowRequestsWithoutApproovToken: configuration.allowRequestsWithoutApproovToken,
                mutateRequest: configuration.mutateRequest,
                logger: logger
            )
        }
        logger.debug(
            """
            Registered WebView scope \(scopeID) with \
            \(configuration.protectedEndpoints.count) protected endpoint(s)
            """
        )

        if reinstallIfReplaced() {
            logger.debug("Installed ApproovWebViewServiceMutator into ApproovService")
        } else {
            logger.debug("ApproovWebViewServiceMutator already installed")
        }
    }

    /// Wraps the current service mutator when it is not this type.
    ///
    /// `ApproovService.initialize` and `setServiceMutator` both replace the
    /// installed mutator. The executor calls this before each signed request,
    /// so scoped requests keep their policy and `mutateRequest` keeps running.
    /// Returns `true` when it had to install the wrapper.
    @discardableResult
    static func reinstallIfReplaced() -> Bool {
        let currentMutator = ApproovService.getServiceMutator()
        guard !(currentMutator is ApproovWebViewServiceMutator) else { return false }
        ApproovService.setServiceMutator(ApproovWebViewServiceMutator(baseMutator: currentMutator))
        return true
    }

    /// Applies the host's `mutateRequest` to a request tagged with a WebView
    /// scope. Other requests pass through unchanged.
    ///
    /// The mutation runs once per signing pass. A host that wraps this mutator
    /// in its own puts two of these in the chain after a reinstall, and the
    /// second one must not apply `mutateRequest` again.
    static func applyScopedMutation(to request: URLRequest) -> URLRequest {
        guard let scopePolicy = scopePolicy(for: request),
            URLProtocol.property(forKey: mutatedRequestProperty, in: request) as? Bool != true
        else { return request }
        scopePolicy.logger.debug("Applying host request mutation for \(request.logDescription)")
        let mutated = scopePolicy.mutateRequest(request)
        let marked = (mutated as NSURLRequest).mutableCopy() as! NSMutableURLRequest
        URLProtocol.setProperty(true, forKey: mutatedRequestProperty, in: marked)
        return marked as URLRequest
    }

    static func setWebViewScope(_ scopeID: String, on request: inout URLRequest) {
        let mutableRequest = (request as NSURLRequest).mutableCopy() as! NSMutableURLRequest
        URLProtocol.setProperty(
            scopeID,
            forKey: requestScopeProperty,
            in: mutableRequest
        )
        request = mutableRequest as URLRequest
    }

    /// Removes a scope's policy once its executor is torn down.
    ///
    /// Without this the static `scopePolicies` map grows for the lifetime of the
    /// process — one entry per web view created — and keeps the captured
    /// `ApproovWebViewConfiguration` and its closures (which may capture secrets)
    /// alive indefinitely.
    static func removeScope(_ scopeID: String) {
        _ = stateQueue.sync {
            scopePolicies.removeValue(forKey: scopeID)
        }
    }

    private static func scopeID(for request: URLRequest) -> String? {
        URLProtocol.property(
            forKey: requestScopeProperty,
            in: request
        ) as? String
    }

    private static func scopePolicy(for request: URLRequest) -> ScopePolicy? {
        guard let scopeID = scopeID(for: request) else {
            return nil
        }

        return stateQueue.sync {
            scopePolicies[scopeID]
        }
    }

    private static func policies(matching urlString: String) -> [ScopePolicy] {
        guard let url = URL(string: urlString) else {
            return []
        }

        return stateQueue.sync {
            scopePolicies.values.filter { policy in
                policy.protectedEndpoints.contains { $0.matches(url) }
            }
        }
    }

    private static func debugLog(
        _ message: @autoclosure () -> String,
        for request: URLRequest
    ) {
        scopePolicy(for: request)?.logger.debug(message())
    }

    private func isAllowedWebViewRequest(
        _ request: URLRequest,
        policy: ScopePolicy
    ) -> Bool {
        guard let url = request.url else {
            return false
        }

        return policy.protectedEndpoints.contains { $0.matches(url) }
    }

    func handlePrecheckResult(_ approovResults: ApproovTokenFetchResult) throws {
        try baseMutator.handlePrecheckResult(approovResults)
    }

    func handleFetchTokenResult(_ approovResults: ApproovTokenFetchResult) throws {
        try baseMutator.handleFetchTokenResult(approovResults)
    }

    func handleFetchSecureStringResult(
        _ approovResults: ApproovTokenFetchResult,
        operation: String,
        key: String
    ) throws {
        try baseMutator.handleFetchSecureStringResult(
            approovResults,
            operation: operation,
            key: key
        )
    }

    func handleFetchCustomJWTResult(_ approovResults: ApproovTokenFetchResult) throws {
        try baseMutator.handleFetchCustomJWTResult(approovResults)
    }

    func handleInterceptorShouldProcessRequest(_ request: URLRequest) throws -> Bool {
        if URLProtocol.property(forKey: Self.signedRequestProperty, in: request) as? Bool == true {
            return false
        }
        if let scopePolicy = Self.scopePolicy(for: request) {
            guard isAllowedWebViewRequest(request, policy: scopePolicy) else {
                Self.debugLog(
                    "Skipping request outside WebView protected allowlist: \(request.logDescription)",
                    for: request
                )
                return false
            }
        }

        return try baseMutator.handleInterceptorShouldProcessRequest(request)
    }

    func handleInterceptorFetchTokenResult(
        _ approovResults: ApproovTokenFetchResult,
        url: String
    ) throws -> Bool {
        // The SDK callback does not identify the request or WebView scope.
        // Never relax policy for unrelated host requests to the same URL.
        try baseMutator.handleInterceptorFetchTokenResult(approovResults, url: url)
    }

    func handleInterceptorHeaderSubstitutionResult(
        _ approovResults: ApproovTokenFetchResult,
        header: String
    ) throws -> Bool {
        try baseMutator.handleInterceptorHeaderSubstitutionResult(
            approovResults,
            header: header
        )
    }

    func handleInterceptorQueryParamSubstitutionResult(
        _ approovResults: ApproovTokenFetchResult,
        queryKey: String
    ) throws -> Bool {
        try baseMutator.handleInterceptorQueryParamSubstitutionResult(
            approovResults,
            queryKey: queryKey
        )
    }

    func handleInterceptorProcessedRequest(
        _ request: URLRequest,
        changes: ApproovRequestMutations
    ) throws -> URLRequest {
        let processedRequest = try baseMutator.handleInterceptorProcessedRequest(
            request,
            changes: changes
        )

        return Self.applyScopedMutation(to: processedRequest)
    }

    func handlePinningShouldProcessRequest(_ request: URLRequest) -> Bool {
        if let scopePolicy = Self.scopePolicy(for: request),
            !isAllowedWebViewRequest(request, policy: scopePolicy)
        {
            scopePolicy.logger.debug(
                "Skipping pinning outside WebView protected allowlist: \(request.logDescription)"
            )
            return false
        }

        return baseMutator.handlePinningShouldProcessRequest(request)
    }
}
