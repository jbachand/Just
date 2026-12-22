// CORS.swift (Just, BRG-10a)
// Pure CORS / preflight / redirect rules of Fetch, ported from the logic in
// JeffJSFetchBridge (needsPreflight, allowOriginOK, filterCORSResponseHeaders,
// preparePreflight, sendPreflight's checks, the redirect delegate's modes) with
// the spec's HTTP-redirect fetch rules (method rewrite, body-header strip,
// cross-origin Authorization strip, 20-hop limit) made explicit. No networking,
// no clock, no globals: the transport (BRG-10b) feeds in responses and a
// timestamp and acts on the verdicts. Header maps use lowercase names.
// Error texts are the JeffJS ones, verbatim.

nonisolated public struct JustFetchFailure: Error, Equatable, Sendable {
    public var name: String
    public var message: String
    public init(name: String = "TypeError", message: String) { self.name = name; self.message = message }
}

nonisolated public enum JustCORS {

    public static let simpleMethods: Set<String> = ["GET", "HEAD", "POST"]
    public static let safelistedRequestHeaders: Set<String> = [
        "accept", "accept-language", "content-language", "content-type", "range"
    ]
    public static let simpleContentTypes: Set<String> = [
        "application/x-www-form-urlencoded", "multipart/form-data", "text/plain"
    ]
    public static let safelistedResponseHeaders: Set<String> = [
        "cache-control", "content-language", "content-length", "content-type",
        "expires", "last-modified", "pragma"
    ]
    /// Fetch §2.2.1 forbidden methods.
    public static let forbiddenMethods: Set<String> = ["CONNECT", "TRACE", "TRACK"]
    /// Fetch §2.2.2 forbidden request-header names (lowercase); `proxy-` and `sec-` are prefixes.
    public static let forbiddenRequestHeaders: Set<String> = [
        "accept-charset", "accept-encoding", "access-control-request-headers", "access-control-request-method",
        "connection", "content-length", "cookie", "cookie2", "date", "dnt", "expect", "host", "keep-alive",
        "origin", "referer", "set-cookie", "te", "trailer", "transfer-encoding", "upgrade", "via",
    ]
    /// Fetch §2.2.2 forbidden response-header names.
    public static let forbiddenResponseHeaders: Set<String> = ["set-cookie", "set-cookie2"]

    public static func isForbiddenRequestHeader(_ name: String) -> Bool {
        let n = name.lowercased()
        return forbiddenRequestHeaders.contains(n) || n.hasPrefix("proxy-") || n.hasPrefix("sec-")
    }

    /// `type/subtype` of a Content-Type value, lowercased, no parameters.
    public static func mimeType(fromContentType contentType: String?) -> String {
        guard let contentType else { return "" }
        return justNetTrim(String(contentType.split(separator: ";", omittingEmptySubsequences: false).first ?? "")).lowercased()
    }

    // MARK: Request classification

    /// Whether a cross-origin request needs a preflight (not a CORS-safelisted method/headers).
    public static func needsPreflight(method: String, headers: [(name: String, value: String)]) -> Bool {
        if !simpleMethods.contains(method.uppercased()) { return true }
        for (name, value) in headers {
            let lower = name.lowercased()
            if !safelistedRequestHeaders.contains(lower) { return true }
            if lower == "content-type", !simpleContentTypes.contains(mimeType(fromContentType: value)) { return true }
        }
        return false
    }

    /// The plan for one request: which of the CORS paths applies.
    public struct Plan: Equatable, Sendable {
        public var crossOrigin: Bool
        public var corsActive: Bool          // enforceCORS && crossOrigin && document origin known
        public var mode: String              // effective mode
        public var method: String            // effective (no-cors downgrades to GET)
        public var headers: [(name: String, value: String)]   // effective (no-cors keeps the safelist)
        public var needsPreflight: Bool
        public var early: JustFetchFailure?  // decided before the network

        public static func == (a: Plan, b: Plan) -> Bool {
            a.crossOrigin == b.crossOrigin && a.corsActive == b.corsActive && a.mode == b.mode
                && a.method == b.method && a.needsPreflight == b.needsPreflight && a.early == b.early
                && a.headers.count == b.headers.count
                && zip(a.headers, b.headers).allSatisfy { $0.name == $1.name && $0.value == $1.value }
        }
    }

    /// `prepareFetch`'s mode logic: same-origin mode across origins fails early,
    /// `no-cors` is downgraded to the simple subset (and left alone when CORS is
    /// not enforced), a non-simple `cors` request needs a preflight.
    public static func plan(method rawMethod: String, mode rawMode: String,
                            headers rawHeaders: [(name: String, value: String)],
                            bodyContentType: String?,
                            target: JustNetURL, documentOrigin: String?,
                            enforceCORS: Bool = true) -> Plan {
        let docOrigin = documentOrigin
        let targetOrigin = JustRequestHeaders.serializedOrigin(target)
        let crossOrigin = docOrigin != nil && targetOrigin != docOrigin!
        let corsActive = enforceCORS && crossOrigin
        var mode = rawMode.isEmpty ? "cors" : rawMode
        var plan = Plan(crossOrigin: crossOrigin, corsActive: corsActive, mode: mode,
                        method: rawMethod.isEmpty ? "GET" : rawMethod.uppercased(),
                        headers: rawHeaders, needsPreflight: false, early: nil)
        if corsActive && mode == "same-origin" {
            plan.early = JustFetchFailure(message: "Failed to fetch: request mode is 'same-origin' but the URL is cross-origin")
            return plan
        }
        if !enforceCORS && mode == "no-cors" { mode = "cors" }
        plan.mode = mode
        if corsActive && mode == "no-cors" {
            if !simpleMethods.contains(plan.method) { plan.method = "GET" }
            plan.headers = plan.headers.filter { safelistedRequestHeaders.contains($0.name.lowercased()) }
        }
        if corsActive && mode == "cors" {
            var pf = plan.headers
            if let ct = bodyContentType, !pf.contains(where: { $0.name.lowercased() == "content-type" }) {
                pf.append(("content-type", ct))
            }
            plan.headers = pf
            plan.needsPreflight = needsPreflight(method: plan.method, headers: pf)
        }
        return plan
    }

    // MARK: Response checks

    /// Fetch §4.9 CORS check on `Access-Control-Allow-Origin` / `-Credentials`.
    public static func allowOriginOK(_ headers: [String: String], origin: String, credentials: Bool) -> Bool {
        guard let raw = headers["access-control-allow-origin"] else { return false }
        let allow = justNetTrim(raw)
        if credentials {
            guard allow == origin else { return false }
            return justNetTrim(headers["access-control-allow-credentials"] ?? "").lowercased() == "true"
        }
        return allow == "*" || allow == origin
    }

    /// The failure for a cors-mode response that does not pass the CORS check.
    public static func corsCheckFailure(url: String, headers: [String: String], origin: String) -> JustFetchFailure {
        let allow = headers["access-control-allow-origin"] ?? "<missing>"
        return JustFetchFailure(message: "Failed to fetch: CORS check failed for \(url) — Access-Control-Allow-Origin: \(allow) does not allow origin \(origin)")
    }

    /// Only safelisted response headers plus those named by
    /// Access-Control-Expose-Headers are visible (`*` exposes all without credentials).
    public static func filterResponseHeaders(_ headers: [String: String], credentials: Bool) -> [String: String] {
        var exposed = safelistedResponseHeaders
        if let list = headers["access-control-expose-headers"] {
            let names = list.split(separator: ",").map { justNetTrim(String($0)).lowercased() }
            if names.contains("*") && !credentials { return headers }
            exposed.formUnion(names)
        }
        return headers.filter { exposed.contains($0.key) }
    }

    // MARK: Preflight

    /// A CORS preflight (OPTIONS) to send before the request.
    public struct Preflight: Equatable, Sendable {
        public var cacheKey: String
        public var method: String
        public var headerNames: [String]       // non-safelisted request headers, sorted, lowercase
        public var origin: String
        public var credentials: Bool
        /// Request headers of the OPTIONS (Origin, Access-Control-Request-*). The transport
        /// adds User-Agent and sends it without credentials (Fetch §4.8).
        public var requestHeaders: [(name: String, value: String)]

        public static func == (a: Preflight, b: Preflight) -> Bool {
            a.cacheKey == b.cacheKey && a.method == b.method && a.headerNames == b.headerNames
                && a.origin == b.origin && a.credentials == b.credentials
                && a.requestHeaders.count == b.requestHeaders.count
                && zip(a.requestHeaders, b.requestHeaders).allSatisfy { $0.name == $1.name && $0.value == $1.value }
        }
    }

    /// The preflight for a request; nil when `cache` still holds a valid result.
    public static func makePreflight(url: String, method: String,
                                     headers: [(name: String, value: String)],
                                     origin: String, credentials: Bool,
                                     cache: inout JustPreflightCache, now: Double) -> Preflight? {
        // Fetch "CORS-unsafe request-header names": not safelisted, or a content-type whose
        // essence is not simple. (JeffJS listed every content-type; this is the spec set.)
        let headerNames = Array(Set(headers.compactMap { h -> String? in
            let n = h.name.lowercased()
            if !safelistedRequestHeaders.contains(n) { return n }
            if n == "content-type", !simpleContentTypes.contains(mimeType(fromContentType: h.value)) { return n }
            return nil
        })).sorted()
        let key = "\(origin)|\(url)|\(method)|\(headerNames.joined(separator: ","))|\(credentials)"
        if cache.isValid(key, now: now) { return nil }
        var req: [(name: String, value: String)] = [("Origin", origin), ("Access-Control-Request-Method", method)]
        if !headerNames.isEmpty {
            req.append(("Access-Control-Request-Headers", headerNames.joined(separator: ",")))
        }
        return Preflight(cacheKey: key, method: method, headerNames: headerNames,
                         origin: origin, credentials: credentials, requestHeaders: req)
    }

    /// Checks a preflight answer. Success is the cache lifetime in seconds
    /// (Access-Control-Max-Age, default 5, capped at 600). `status` 0 = not HTTP.
    public static func checkPreflight(_ pf: Preflight, status: Int, headers map: [String: String])
        -> Result<Double, JustFetchFailure> {
        if status == 0 {
            return .failure(JustFetchFailure(message: "Failed to fetch: preflight did not return an HTTP response"))
        }
        guard (200...299).contains(status) else {
            return .failure(JustFetchFailure(message: "Failed to fetch: preflight returned HTTP \(status)"))
        }
        guard allowOriginOK(map, origin: pf.origin, credentials: pf.credentials) else {
            return .failure(JustFetchFailure(message: "Failed to fetch: preflight Access-Control-Allow-Origin does not allow \(pf.origin)"))
        }
        let allowedMethods = Set((map["access-control-allow-methods"] ?? "")
            .split(separator: ",").map { justNetTrim(String($0)).uppercased() })
        if !(allowedMethods.contains(pf.method.uppercased())
             || (allowedMethods.contains("*") && !pf.credentials)
             || simpleMethods.contains(pf.method.uppercased())) {
            return .failure(JustFetchFailure(message: "Failed to fetch: method \(pf.method) is not allowed by Access-Control-Allow-Methods"))
        }
        let allowedHeaders = Set((map["access-control-allow-headers"] ?? "")
            .split(separator: ",").map { justNetTrim(String($0)).lowercased() })
        let wildcard = allowedHeaders.contains("*") && !pf.credentials
        for name in pf.headerNames {
            if !wildcard && !allowedHeaders.contains(name) {
                return .failure(JustFetchFailure(message: "Failed to fetch: header \(name) is not allowed by Access-Control-Allow-Headers"))
            }
        }
        let age = map["access-control-max-age"].flatMap { Int(justNetTrim($0)) } ?? 5
        return .success(min(Double(age), 600))
    }

    // MARK: Redirects (Fetch "HTTP-redirect fetch")

    public static let maxRedirects = 20

    /// The state carried across a request's redirect hops.
    public struct RedirectState: Sendable {
        public var count = 0
        /// Origin tainted by a cross-origin hop in cors mode: `Origin: null` from now on.
        public var originTainted = false
        public init() {}
    }

    public enum RedirectVerdict: Sendable {
        /// Not a redirect status or no Location: the response is final.
        case notRedirect
        /// `redirect: manual` — hand the 3xx back as an opaque redirect.
        case manual
        /// Follow with these changes.
        case follow(RedirectNext)
        /// Network error with this failure.
        case failure(JustFetchFailure)
    }

    public struct RedirectNext: Sendable {
        public var url: JustNetURL
        public var method: String
        public var dropBody: Bool
        /// Lowercase header names to delete from the next request.
        public var removeHeaders: [String]
        public var state: RedirectState
    }

    /// The decision for one 3xx response.
    /// - Parameters:
    ///   - redirectMode: `follow` / `manual` / `error`.
    ///   - location: the Location header value, nil if absent.
    ///   - requestMode: the request's effective mode; `isCORSCheckedResponse` is whether this
    ///     hop needs the CORS check (cors mode, cross-origin to the document); the caller
    ///     passes the redirect response's lowercase headers for it.
    public static func redirect(status: Int, location: String?,
                                redirectMode: String,
                                current: JustNetURL, method: String,
                                requestMode: String, documentOrigin: String?,
                                credentialsInclude: Bool,
                                responseHeaders: [String: String],
                                state: RedirectState) -> RedirectVerdict {
        guard [301, 302, 303, 307, 308].contains(status), let location else { return .notRedirect }
        switch redirectMode {
        case "manual": return .manual
        case "error":
            return .failure(JustFetchFailure(message: "Failed to fetch: redirect was not followed (redirect: \"error\")"))
        default: break
        }
        // A cross-origin cors-mode redirect response must itself pass the CORS check.
        if requestMode == "cors", let docOrigin = documentOrigin,
           let o = JustRequestHeaders.serializedOrigin(current), o != docOrigin,
           !allowOriginOK(responseHeaders, origin: state.originTainted ? "null" : docOrigin, credentials: credentialsInclude) {
            return .failure(corsCheckFailure(url: current.string, headers: responseHeaders, origin: docOrigin))
        }
        guard let next = current.resolving(location) else {
            return .failure(JustFetchFailure(message: "Failed to fetch: redirect to an invalid URL"))
        }
        guard next.scheme == "http" || next.scheme == "https" else {
            return .failure(JustFetchFailure(message: "Failed to fetch: redirect to a non-HTTP(S) URL"))
        }
        var st = state
        st.count += 1
        if st.count > maxRedirects {
            return .failure(JustFetchFailure(message: "Failed to fetch: too many redirects"))
        }
        let crossOriginHop = !JustRequestHeaders.sameOrigin(current, next)
        if requestMode == "cors" && (!next.username.isEmpty || !next.password.isEmpty) && crossOriginHop {
            return .failure(JustFetchFailure(message: "Failed to fetch: redirect URL contains credentials"))
        }
        var newMethod = method.uppercased()
        var dropBody = false
        if ((status == 301 || status == 302) && newMethod == "POST")
            || (status == 303 && newMethod != "GET" && newMethod != "HEAD") {
            newMethod = "GET"
            dropBody = true
        }
        var remove: [String] = []
        if dropBody { remove += ["content-encoding", "content-language", "content-location", "content-type"] }
        if crossOriginHop {
            remove.append("authorization")
            // Simplification of Fetch's tainted-origin rule: any cross-origin hop taints.
            if requestMode == "cors" { st.originTainted = true }
        }
        return .follow(RedirectNext(url: next, method: newMethod, dropBody: dropBody, removeHeaders: remove, state: st))
    }
}

// MARK: - Preflight result cache

/// Per-realm preflight cache (Fetch §4.8 "CORS-preflight cache"): a value type owned
/// by the fetch implementation, never a global. `now` is supplied by the caller.
nonisolated public struct JustPreflightCache: Sendable {
    private var expiry: [String: Double] = [:]
    public init() {}

    public func isValid(_ key: String, now: Double) -> Bool {
        guard let e = expiry[key] else { return false }
        return e > now
    }

    public mutating func store(_ key: String, maxAge: Double, now: Double) {
        if maxAge > 0 { expiry[key] = now + maxAge }
    }

    public mutating func purge(now: Double) {
        expiry = expiry.filter { $0.value > now }
    }

    public var count: Int { expiry.count }
}
