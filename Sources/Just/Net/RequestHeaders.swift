// RequestHeaders.swift (Just, BRG-10a)
// The request headers a browser computes for every fetch: `Referer` (Referrer
// Policy §8.3 + Fetch "main fetch" referrer step) and the Fetch Metadata headers
// `Sec-Fetch-Site/Mode/Dest/User`. Pure functions of (client document URL,
// target URL, mode, destination, request referrer, policies, redirect chain).
// Logic ported verbatim from JeffJSRequestHeaders (rules unchanged); the data
// types are Foundation-free value types.
//
// Contract gap: BRG-05a (WHATWG URL) is not merged. `JustNetURL` below is the
// smallest URL record this file needs (scheme, userinfo, host, port, path, query,
// fragment) with a tolerant parser and reference resolver. When BRG-05a lands,
// replace its body with a thin view over the real parser; the rest of the file
// and CORS.swift only use the stored fields and `init?(_:)` / `resolving(_:)`.
//
//   * Referrer Policy §8.3: referrer stripped of credentials and fragment (§8.4),
//     only http(s) referrers sent, > 4096 bytes cut to origin, policy chooses
//     full URL / origin / none; then WebKit's ITP trim of cross-site referrers
//     to the origin (`trimCrossSiteReferrer`, on by default).
//   * Fetch Metadata §2/§5.1: sent only to a potentially trustworthy URL.

// MARK: - Minimal URL record (see contract gap above)

nonisolated public struct JustNetURL: Equatable, Sendable {
    public var scheme: String          // lowercased, no ':'
    public var username: String = ""
    public var password: String = ""
    public var host: String?           // lowercased, no brackets for IPv6
    public var port: Int?              // nil when absent or the scheme default
    public var path: String            // opaque path for non-hierarchical schemes
    public var query: String?          // without '?'
    public var fragment: String?       // without '#'

    public init(scheme: String, host: String?, port: Int? = nil, path: String,
                query: String? = nil, fragment: String? = nil,
                username: String = "", password: String = "") {
        self.scheme = scheme; self.host = host; self.port = port; self.path = path
        self.query = query; self.fragment = fragment
        self.username = username; self.password = password
    }

    nonisolated static func defaultPort(_ scheme: String) -> Int? {
        switch scheme {
        case "http", "ws": return 80
        case "https", "wss": return 443
        case "ftp": return 21
        default: return nil
        }
    }

    nonisolated static func isSpecial(_ scheme: String) -> Bool {
        switch scheme {
        case "http", "https", "ws", "wss", "ftp", "file": return true
        default: return false
        }
    }

    /// Parses an absolute URL string; nil when it has no scheme or a bad authority.
    public init?(_ string: String) {
        var s = Substring(string)
        while let f = s.first, f.isWhitespace { s.removeFirst() }
        while let l = s.last, l.isWhitespace { s.removeLast() }
        guard let colon = s.firstIndex(of: ":") else { return nil }
        let sch = s[s.startIndex..<colon]
        guard let f = sch.first, f.isASCII, f.isLetter,
              sch.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") })
        else { return nil }
        let scheme = sch.lowercased()
        var rest = s[s.index(after: colon)...]
        // fragment, query
        var fragment: String?
        if let h = rest.firstIndex(of: "#") { fragment = String(rest[rest.index(after: h)...]); rest = rest[..<h] }
        var query: String?
        if let q = rest.firstIndex(of: "?") { query = String(rest[rest.index(after: q)...]); rest = rest[..<q] }
        if JustNetURL.isSpecial(scheme) {
            // Tolerate backslashes as slashes (WHATWG special schemes).
            let norm = String(rest).replacingBackslashes()
            rest = Substring(norm)
            var r = rest
            // Skip any run of slashes after the scheme (http:/// , http:\\ ...).
            var slashes = 0
            while r.hasPrefix("/") { r = r.dropFirst(); slashes += 1 }
            if scheme == "file" {
                if slashes == 2 {
                    let auth = r.prefix { $0 != "/" }
                    let p = r.dropFirst(auth.count)
                    self.init(scheme: scheme, host: auth.lowercased(), path: JustNetURL.removeDotSegments(p.isEmpty ? "/" : String(p)),
                              query: query, fragment: fragment)
                } else {
                    self.init(scheme: scheme, host: "", path: JustNetURL.removeDotSegments("/" + String(r)),
                              query: query, fragment: fragment)
                }
                return
            }
            let authority = r.prefix { $0 != "/" }
            let pathPart = r.dropFirst(authority.count)
            guard let parsed = JustNetURL.parseAuthority(authority, scheme: scheme), let host = parsed.host, !host.isEmpty
            else { return nil }
            self.init(scheme: scheme, host: host, port: parsed.port,
                      path: JustNetURL.removeDotSegments(pathPart.isEmpty ? "/" : String(pathPart)),
                      query: query, fragment: fragment, username: parsed.user, password: parsed.pass)
            return
        }
        if rest.hasPrefix("//") {
            let r = rest.dropFirst(2)
            let authority = r.prefix { $0 != "/" }
            let pathPart = r.dropFirst(authority.count)
            guard let parsed = JustNetURL.parseAuthority(authority, scheme: scheme) else { return nil }
            self.init(scheme: scheme, host: parsed.host, port: parsed.port, path: String(pathPart),
                      query: query, fragment: fragment, username: parsed.user, password: parsed.pass)
            return
        }
        self.init(scheme: scheme, host: nil, path: String(rest), query: query, fragment: fragment)
    }

    nonisolated private static func parseAuthority(_ a: Substring, scheme: String)
        -> (user: String, pass: String, host: String?, port: Int?)? {
        var auth = a
        var user = "", pass = ""
        if let at = auth.lastIndex(of: "@") {
            let info = auth[..<at]
            auth = auth[auth.index(after: at)...]
            if let c = info.firstIndex(of: ":") {
                user = String(info[..<c]); pass = String(info[info.index(after: c)...])
            } else { user = String(info) }
        }
        var hostPart = auth
        var portStr: Substring?
        if auth.hasPrefix("[") {
            guard let close = auth.firstIndex(of: "]") else { return nil }
            hostPart = auth[auth.index(after: auth.startIndex)..<close]
            let after = auth[auth.index(after: close)...]
            if after.hasPrefix(":") { portStr = after.dropFirst() } else if !after.isEmpty { return nil }
        } else if let c = auth.lastIndex(of: ":") {
            hostPart = auth[..<c]
            portStr = auth[auth.index(after: c)...]
        }
        var port: Int?
        if let p = portStr, !p.isEmpty {
            guard p.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(p), n <= 65535 else { return nil }
            port = n == defaultPort(scheme) ? nil : n
        }
        return (user, pass, hostPart.lowercased(), port)
    }

    nonisolated static func removeDotSegments(_ path: String) -> String {
        var out: [Substring] = []
        let segs = path.split(separator: "/", omittingEmptySubsequences: false)
        for (i, seg) in segs.enumerated() {
            let last = i == segs.count - 1
            if seg == "." { if last { out.append("") }; continue }
            if seg == ".." {
                if out.count > 1 { out.removeLast() }
                if last { out.append("") }
                continue
            }
            out.append(seg)
        }
        let joined = out.joined(separator: "/")
        return joined.hasPrefix("/") ? joined : "/" + joined
    }

    /// Resolves `reference` against this URL (RFC 3986 §5.2 / WHATWG basic URL parser).
    public func resolving(_ reference: String) -> JustNetURL? {
        if let abs = JustNetURL(reference), !(reference.first == "/" ) { return abs }
        guard host != nil else { return nil }                   // opaque base cannot resolve
        var ref = Substring(reference)
        while let f = ref.first, f.isWhitespace { ref.removeFirst() }
        if JustNetURL.isSpecial(scheme) { ref = Substring(String(ref).replacingBackslashes()) }
        var out = self
        out.fragment = nil
        var frag: String?
        if let h = ref.firstIndex(of: "#") { frag = String(ref[ref.index(after: h)...]); ref = ref[..<h] }
        var q: String?
        var hasQ = false
        if let qi = ref.firstIndex(of: "?") { q = String(ref[ref.index(after: qi)...]); hasQ = true; ref = ref[..<qi] }
        if ref.hasPrefix("//") {
            return JustNetURL("\(scheme):" + reference)
        }
        if ref.isEmpty {
            if hasQ { out.query = q }
        } else if ref.hasPrefix("/") {
            out.path = JustNetURL.removeDotSegments(String(ref)); out.query = hasQ ? q : nil
        } else {
            let dir = path.lastIndex(of: "/").map { String(path[...$0]) } ?? "/"
            out.path = JustNetURL.removeDotSegments(dir + String(ref)); out.query = hasQ ? q : nil
        }
        out.fragment = frag
        return out
    }

    /// The serialization (credentials and fragment included).
    public var string: String {
        var s = scheme + ":"
        if let host {
            s += "//"
            if !username.isEmpty || !password.isEmpty {
                s += username
                if !password.isEmpty { s += ":" + password }
                s += "@"
            }
            s += host.contains(":") ? "[\(host)]" : host
            if let port { s += ":\(port)" }
        }
        s += path
        if let query { s += "?" + query }
        if let fragment { s += "#" + fragment }
        return s
    }
}

nonisolated extension String {
    nonisolated fileprivate func replacingBackslashes() -> String {
        contains("\\") ? String(map { $0 == "\\" ? "/" : $0 }) : self
    }
}

// MARK: - Referrer policy

nonisolated public enum JustReferrerPolicy: String, Sendable, CaseIterable {
    case empty = ""
    case noReferrer = "no-referrer"
    case noReferrerWhenDowngrade = "no-referrer-when-downgrade"
    case sameOrigin = "same-origin"
    case origin = "origin"
    case strictOrigin = "strict-origin"
    case originWhenCrossOrigin = "origin-when-cross-origin"
    case strictOriginWhenCrossOrigin = "strict-origin-when-cross-origin"
    case unsafeURL = "unsafe-url"

    /// Referrer Policy §3 default (HTML: strict-origin-when-cross-origin).
    public static let defaultPolicy: JustReferrerPolicy = .strictOriginWhenCrossOrigin

    /// A policy token, ASCII case-insensitive; unknown tokens give nil.
    public init?(token: String?) {
        guard let t = token else { return nil }
        self.init(rawValue: justNetTrim(t).lowercased())
    }

    /// §8.1: comma-separated tokens, the last recognised non-empty one wins.
    public static func fromHeader(_ value: String?) -> JustReferrerPolicy? {
        guard let value else { return nil }
        var policy: JustReferrerPolicy?
        for part in value.split(separator: ",") {
            if let p = JustReferrerPolicy(token: String(part)), p != .empty { policy = p }
        }
        return policy
    }

    /// HTML `<meta name="referrer">`: legacy keywords mapped; empty/unknown ignored.
    public static func fromMetaContent(_ content: String?) -> JustReferrerPolicy? {
        guard let c = content else { return nil }
        let v = justNetTrim(c).lowercased()
        if v.isEmpty { return nil }
        switch v {
        case "never": return .noReferrer
        case "default": return defaultPolicy
        case "always": return .unsafeURL
        case "origin-when-crossorigin": return .originWhenCrossOrigin
        default:
            let p = JustReferrerPolicy(rawValue: v)
            return p == .empty ? nil : p
        }
    }

    /// The request's own policy, else the document's, else the default.
    public static func effective(request: JustReferrerPolicy,
                                 document: JustReferrerPolicy) -> JustReferrerPolicy {
        if request != .empty { return request }
        if document != .empty { return document }
        return defaultPolicy
    }
}

/// ASCII whitespace trim (space, tab, LF, CR, FF), shared by the Net files.
nonisolated func justNetTrim(_ s: String) -> String {
    func ws(_ c: Character) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{0C}" }
    var sub = Substring(s)
    while let f = sub.first, ws(f) { sub.removeFirst() }
    while let l = sub.last, ws(l) { sub.removeLast() }
    return String(sub)
}

/// A request's referrer (Fetch §2.2.5).
nonisolated public enum JustRequestReferrer: Equatable, Sendable {
    case client
    case noReferrer
    case url(JustNetURL)

    /// Fetch's `Request` constructor step for `init.referrer`.
    public static func fromInit(_ value: String?, baseURL: JustNetURL?, clientURL: JustNetURL?) -> JustRequestReferrer {
        guard let value else { return .client }
        if value.isEmpty { return .noReferrer }
        if value == "about:client" { return .client }
        let parsed: JustNetURL? = JustNetURL(value) ?? baseURL?.resolving(value)
        guard let parsed else { return .client }
        if let clientURL, JustRequestHeaders.sameOrigin(parsed, clientURL) { return .url(parsed) }
        return .client
    }
}

// MARK: - Header computation

nonisolated public enum JustRequestHeaders {

    /// Headers removed from a request before the computed ones are set
    /// (`Referer` and `Sec-*` are forbidden request headers).
    public static let ownedHeaderNames = ["Referer", "Sec-Fetch-Site", "Sec-Fetch-Mode", "Sec-Fetch-Dest", "Sec-Fetch-User"]

    /// The browser-computed headers for one request. Parameters are those of
    /// JeffJSRequestHeaders.headers (documentURL nil = no client).
    public static func headers(documentURL: JustNetURL?,
                               target: JustNetURL,
                               mode: String,
                               destination: String,
                               referrer: JustRequestReferrer = .client,
                               policy: JustReferrerPolicy = .empty,
                               documentPolicy: JustReferrerPolicy = .empty,
                               previousURLs: [JustNetURL] = [],
                               userNavigation: Bool = false,
                               sendUserHeader: Bool = false,
                               trimCrossSiteReferrer: Bool = true) -> [String: String] {
        var out: [String: String] = [:]
        let effectivePolicy = JustReferrerPolicy.effective(request: policy, document: documentPolicy)
        let source: JustNetURL? = {
            switch referrer {
            case .client: return userNavigation ? nil : documentURL
            case .noReferrer: return nil
            case .url(let u): return u
            }
        }()
        if let source, var value = referrerValue(source: source, target: target, policy: effectivePolicy) {
            if trimCrossSiteReferrer, !sameSite(source, target),
               let originOnly = strippedReferrer(source, originOnly: true) {
                value = originOnly
            }
            out["Referer"] = value
        }
        if isPotentiallyTrustworthy(target) {
            out["Sec-Fetch-Dest"] = destination.isEmpty ? "empty" : destination
            out["Sec-Fetch-Mode"] = mode.isEmpty ? "cors" : mode
            if userNavigation || documentURL == nil {
                out["Sec-Fetch-Site"] = "none"
            } else {
                out["Sec-Fetch-Site"] = fetchSite(initiator: documentURL!, urls: previousURLs + [target])
            }
            if userNavigation && sendUserHeader && mode == "navigate" { out["Sec-Fetch-User"] = "?1" }
        }
        return out
    }

    /// Replaces the owned headers of an ordered header list with `headers(…)`.
    public static func apply(to request: inout [(name: String, value: String)],
                             documentURL: JustNetURL?,
                             target: JustNetURL,
                             mode: String,
                             destination: String,
                             referrer: JustRequestReferrer = .client,
                             policy: JustReferrerPolicy = .empty,
                             documentPolicy: JustReferrerPolicy = .empty,
                             previousURLs: [JustNetURL] = [],
                             userNavigation: Bool = false,
                             sendUserHeader: Bool = false,
                             trimCrossSiteReferrer: Bool = true) {
        let owned = Set(ownedHeaderNames.map { $0.lowercased() })
        request.removeAll { owned.contains($0.name.lowercased()) }
        let computed = headers(documentURL: documentURL, target: target, mode: mode, destination: destination,
                               referrer: referrer, policy: policy, documentPolicy: documentPolicy,
                               previousURLs: previousURLs, userNavigation: userNavigation,
                               sendUserHeader: sendUserHeader, trimCrossSiteReferrer: trimCrossSiteReferrer)
        for name in ownedHeaderNames { if let v = computed[name] { request.append((name, v)) } }
    }

    // MARK: Referrer Policy §8.3

    /// The `Referer` value for `source` → `target` under `policy`, or nil.
    public static func referrerValue(source: JustNetURL, target: JustNetURL, policy: JustReferrerPolicy) -> String? {
        guard let full = strippedReferrer(source, originOnly: false),
              let originOnly = strippedReferrer(source, originOnly: true) else { return nil }
        let url = full.utf8.count > 4096 ? originOnly : full      // §8.3 step 6
        let downgrade = isPotentiallyTrustworthy(source) && !isPotentiallyTrustworthy(target)
        let same = sameOrigin(source, target)
        switch policy == .empty ? JustReferrerPolicy.defaultPolicy : policy {
        case .noReferrer: return nil
        case .origin: return originOnly
        case .unsafeURL: return url
        case .strictOrigin: return downgrade ? nil : originOnly
        case .strictOriginWhenCrossOrigin, .empty:
            if same { return url }
            return downgrade ? nil : originOnly
        case .sameOrigin: return same ? url : nil
        case .originWhenCrossOrigin: return same ? url : originOnly
        case .noReferrerWhenDowngrade: return downgrade ? nil : url
        }
    }

    /// §8.4 "strip url for use as a referrer". Only http(s) URLs are referrers.
    public static func strippedReferrer(_ url: JustNetURL, originOnly: Bool) -> String? {
        guard url.scheme == "http" || url.scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        var s = url.scheme + "://" + (host.contains(":") ? "[\(host)]" : host)
        if let p = url.port, p != JustNetURL.defaultPort(url.scheme) { s += ":\(p)" }
        if originOnly { return s + "/" }
        s += url.path.isEmpty ? "/" : url.path
        if let q = url.query { s += "?" + q }
        return s
    }

    // MARK: Origins and sites

    /// A tuple origin, or nil for an opaque origin.
    public nonisolated struct Origin: Equatable, Sendable {
        public let scheme: String
        public let host: String
        public let port: Int
    }

    public static func origin(of url: JustNetURL) -> Origin? {
        if url.scheme == "blob", let inner = JustNetURL(url.path) { return origin(of: inner) }
        guard ["http", "https", "ws", "wss"].contains(url.scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return Origin(scheme: url.scheme, host: host, port: url.port ?? JustNetURL.defaultPort(url.scheme) ?? 0)
    }

    /// ASCII serialization of the origin (`Origin` header value), nil if opaque.
    public static func serializedOrigin(_ url: JustNetURL) -> String? {
        guard let o = origin(of: url) else { return nil }
        let host = o.host.contains(":") ? "[\(o.host)]" : o.host
        return o.port == JustNetURL.defaultPort(o.scheme) ? "\(o.scheme)://\(host)" : "\(o.scheme)://\(host):\(o.port)"
    }

    public static func sameOrigin(_ a: JustNetURL, _ b: JustNetURL) -> Bool {
        guard let oa = origin(of: a), let ob = origin(of: b) else { return false }
        return oa == ob
    }

    /// HTML "same site" (schemeful).
    public static func sameSite(_ a: JustNetURL, _ b: JustNetURL) -> Bool {
        guard let oa = origin(of: a), let ob = origin(of: b) else { return false }
        guard oa.scheme == ob.scheme else { return false }
        if oa.host == ob.host { return true }
        guard let ra = registrableDomain(oa.host), let rb = registrableDomain(ob.host) else { return false }
        return ra == rb
    }

    /// Fetch Metadata §5.1 `Sec-Fetch-Site` over a redirect chain.
    public static func fetchSite(initiator: JustNetURL, urls: [JustNetURL]) -> String {
        var value = "same-origin"
        for url in urls {
            if sameOrigin(initiator, url) { continue }
            value = "same-site"
            if !sameSite(initiator, url) { return "cross-site" }
        }
        return value
    }

    /// Secure Contexts §3.1/§3.2 "potentially trustworthy URL".
    public static func isPotentiallyTrustworthy(_ url: JustNetURL) -> Bool {
        switch url.scheme {
        case "https", "wss", "file", "data": return true
        case "about":
            let s = url.string.lowercased()
            return s == "about:blank" || s == "about:srcdoc"
        case "http", "ws":
            guard var host = url.host else { return false }
            if host.hasSuffix(".") { host.removeLast() }
            if host == "localhost" || host.hasSuffix(".localhost") { return true }
            if host == "::1" { return true }
            let parts = host.split(separator: ".")
            if parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }), parts[0] == "127" { return true }
            return false
        default:
            return false
        }
    }

    // MARK: Registrable domain

    /// The registrable domain (eTLD+1) of `host`, nil when it has none. Abridged
    /// PSL (see `multiLabelSuffixes`). W1 decision (§4 BRG-05a row): merge with the
    /// cookie package's table into one `JustPublicSuffix` when that lands.
    public static func registrableDomain(_ host: String) -> String? {
        var h = host.lowercased()
        if h.hasSuffix(".") { h.removeLast() }
        if h.contains(":") { return nil }   // IPv6
        let labels = h.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2, !labels.contains(where: { $0.isEmpty }) else { return nil }
        if labels.allSatisfy({ UInt8($0) != nil }) { return nil }   // IPv4
        var suffixLabels = 1
        let maxCheck = min(4, labels.count)
        if maxCheck >= 2 {
            for n in stride(from: maxCheck, through: 2, by: -1) {
                let candidate = labels.suffix(n).joined(separator: ".")
                if multiLabelSuffixes.contains(candidate) { suffixLabels = n; break }
            }
        }
        guard labels.count > suffixLabels else { return nil }
        return labels.suffix(suffixLabels + 1).joined(separator: ".")
    }

    /// Multi-label public suffixes (Public Suffix List, abridged).
    static let multiLabelSuffixes: Set<String> = [
        // United Kingdom
        "co.uk", "org.uk", "me.uk", "ltd.uk", "plc.uk", "net.uk", "sch.uk", "ac.uk", "gov.uk", "nhs.uk", "police.uk",
        // Australia / New Zealand
        "com.au", "net.au", "org.au", "edu.au", "gov.au", "asn.au", "id.au",
        "co.nz", "net.nz", "org.nz", "govt.nz", "ac.nz", "geek.nz", "school.nz",
        // Asia
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp", "ed.jp", "gr.jp", "lg.jp",
        "co.kr", "ne.kr", "or.kr", "go.kr", "ac.kr", "re.kr",
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "ac.cn",
        "com.hk", "net.hk", "org.hk", "gov.hk", "edu.hk", "idv.hk",
        "com.tw", "net.tw", "org.tw", "gov.tw", "edu.tw", "idv.tw",
        "com.sg", "net.sg", "org.sg", "gov.sg", "edu.sg",
        "com.my", "net.my", "org.my", "gov.my", "edu.my",
        "co.in", "net.in", "org.in", "firm.in", "gen.in", "ind.in", "ac.in", "gov.in", "edu.in",
        "co.id", "or.id", "ac.id", "go.id", "web.id",
        "co.th", "in.th", "ac.th", "go.th", "or.th",
        "com.ph", "net.ph", "org.ph", "gov.ph", "edu.ph",
        "com.vn", "net.vn", "org.vn", "gov.vn", "edu.vn",
        "com.pk", "net.pk", "org.pk", "gov.pk", "edu.pk",
        "co.il", "org.il", "net.il", "ac.il", "gov.il",
        "com.tr", "net.tr", "org.tr", "gov.tr", "edu.tr",
        "com.sa", "net.sa", "org.sa", "gov.sa", "edu.sa",
        "co.ae", "net.ae", "org.ae", "gov.ae",
        // Americas
        "com.br", "net.br", "org.br", "gov.br", "edu.br", "art.br", "blog.br",
        "com.mx", "net.mx", "org.mx", "gob.mx", "edu.mx",
        "com.ar", "net.ar", "org.ar", "gob.ar", "gov.ar", "edu.ar",
        "com.co", "net.co", "org.co", "gov.co", "edu.co",
        "com.pe", "net.pe", "org.pe", "gob.pe", "edu.pe",
        "com.ve", "co.ve", "com.ec", "com.uy", "com.py", "com.bo",
        "qc.ca", "on.ca", "bc.ca", "ab.ca",
        // Europe / Africa
        "co.at", "or.at", "ac.at", "gv.at",
        "com.pl", "net.pl", "org.pl", "gov.pl", "edu.pl",
        "com.es", "nom.es", "org.es", "gob.es", "edu.es",
        "com.pt", "org.pt", "gov.pt", "edu.pt",
        "com.gr", "net.gr", "org.gr", "gov.gr", "edu.gr",
        "com.ua", "net.ua", "org.ua", "gov.ua", "in.ua",
        "com.ru", "net.ru", "org.ru", "msk.ru", "spb.ru",
        "co.za", "org.za", "net.za", "gov.za", "ac.za", "web.za",
        "com.ng", "org.ng", "gov.ng", "edu.ng",
        "co.ke", "or.ke", "ac.ke", "go.ke",
        "com.eg", "org.eg", "gov.eg", "edu.eg",
        // Private suffixes (PSL "PRIVATE DOMAINS" section, the common hosts)
        "github.io", "githubusercontent.com", "gitlab.io", "herokuapp.com",
        "appspot.com", "blogspot.com", "firebaseapp.com", "web.app", "page.link",
        "cloudfront.net", "s3.amazonaws.com", "elasticbeanstalk.com",
        "azurewebsites.net", "cloudapp.net", "azureedge.net", "azurestaticapps.net", "trafficmanager.net",
        "netlify.app", "vercel.app", "now.sh", "pages.dev", "workers.dev",
        "fly.dev", "onrender.com", "glitch.me", "repl.co", "surge.sh",
        "global.ssl.fastly.net", "myshopify.com", "wixsite.com",
        "blogspot.co.uk", "readthedocs.io", "ngrok.io", "ngrok-free.app",
        "dyndns.org", "duckdns.org",
    ]
}
