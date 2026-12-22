// WHATWGURL.swift — BRG-05a: the WHATWG URL Standard parser, pure Swift (decision D98).
//
// One parser for URL, fetch, cookies, referrer, WebSocket, Location and baseURI. Foundation's `URL` is never
// used for web semantics. No engine dependency: input is a Swift `String` or UTF-16 code units (lone surrogates
// become U+FFFD, as USVString conversion does); output is a `WHATWGURL` record with the spec's getters/setters.
//
// Foundation use (the only one): `precomposedStringWithCompatibilityMapping` (NFKC) inside the minimal IDNA
// mapping step of `WHATWGURL.domainToASCII`. Punycode (RFC 3492) is implemented here. IDNA is UTS #46 with
// CheckHyphens=false, CheckBidi/CheckJoiners=false, Transitional=false, VerifyDnsLength=false (what URL asks for),
// approximated by NFKC + lowercase + deletion of ignorable code points + ideographic-stop folding; the full UTS46
// mapping/validity tables are NOT included (follow-up: ICU-free table generation).
//
// Stored-property shape is plain Swift Strings: the parser is not on any VM hot path.

import Foundation

// MARK: - Host

nonisolated enum WHATWGHost: Equatable {
    case domain(String)
    case ipv4(UInt32)
    case ipv6([UInt16])      // eight pieces
    case opaque(String)
    case empty

    nonisolated var serialized: String {
        switch self {
        case .domain(let s), .opaque(let s): return s
        case .empty: return ""
        case .ipv4(let a):
            return "\(a >> 24).\((a >> 16) & 255).\((a >> 8) & 255).\(a & 255)"
        case .ipv6(let p): return "[" + WHATWGURL.serializeIPv6(p) + "]"
        }
    }
}

// MARK: - Percent-encode sets

nonisolated enum WHATWGEncodeSet {
    case c0Control, fragment, query, specialQuery, path, userinfo, component, formURLEncoded

    /// Is ASCII code point `c` (< 0x80) in the set? Everything above 0x7E is always in every set.
    nonisolated func contains(_ c: UInt32) -> Bool {
        if c <= 0x1F || c > 0x7E { return true }
        switch self {
        case .c0Control: return false
        case .fragment: return c == 0x20 || c == 0x22 || c == 0x3C || c == 0x3E || c == 0x60
        case .query: return c == 0x20 || c == 0x22 || c == 0x23 || c == 0x3C || c == 0x3E
        case .specialQuery: return c == 0x27 || WHATWGEncodeSet.query.contains(c)
        case .path:
            return c == 0x3F || c == 0x5E || c == 0x60 || c == 0x7B || c == 0x7D || WHATWGEncodeSet.query.contains(c)
        case .userinfo:
            switch c {
            case 0x2F, 0x3A, 0x3B, 0x3D, 0x40, 0x5B, 0x5C, 0x5D, 0x7C: return true
            default: return WHATWGEncodeSet.path.contains(c)
            }
        case .component:
            return (c >= 0x24 && c <= 0x26) || c == 0x2B || c == 0x2C || WHATWGEncodeSet.userinfo.contains(c)
        case .formURLEncoded:
            return c != 0x2A && c != 0x2D && c != 0x2E && c != 0x5F
                && !((c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A))
        }
    }
}

nonisolated private let hexUpper: [UInt8] = Array("0123456789ABCDEF".utf8)

// MARK: - URL record

nonisolated enum WHATWGPath: Equatable {
    case opaque(String)
    case list([String])
}

nonisolated struct WHATWGURL: Equatable {
    var scheme: String = ""
    var username: String = ""
    var password: String = ""
    var host: WHATWGHost? = nil
    var port: Int? = nil
    var path: WHATWGPath = .list([])
    var query: String? = nil
    var fragment: String? = nil

    // MARK: Special schemes

    nonisolated static func defaultPort(_ scheme: String) -> Int? {
        switch scheme {
        case "ftp": return 21
        case "http", "ws": return 80
        case "https", "wss": return 443
        default: return nil
        }
    }
    nonisolated static func isSpecialScheme(_ s: String) -> Bool {
        switch s {
        case "ftp", "file", "http", "https", "ws", "wss": return true
        default: return false
        }
    }
    nonisolated var isSpecial: Bool { WHATWGURL.isSpecialScheme(scheme) }
    nonisolated var hasOpaquePath: Bool { if case .opaque = path { return true }; return false }
    nonisolated var includesCredentials: Bool { !username.isEmpty || !password.isEmpty }
    nonisolated var cannotHaveCredentialsOrPort: Bool {
        if host == nil || host == .empty { return true }
        return scheme == "file"
    }

    // MARK: Public API (URL constructor / parse)

    /// `new URL(input, base)`. Returns nil on failure (the caller throws TypeError).
    nonisolated static func parse(_ input: String, base: String? = nil) -> WHATWGURL? {
        var b: WHATWGURL? = nil
        if let base { guard let p = WHATWGURL.parse(input: Array(base.unicodeScalars.map { $0.value }), base: nil) else { return nil }; b = p }
        return WHATWGURL.parse(input: Array(input.unicodeScalars.map { $0.value }), base: b)
    }
    nonisolated static func parse(_ input: String, base: WHATWGURL?) -> WHATWGURL? {
        WHATWGURL.parse(input: Array(input.unicodeScalars.map { $0.value }), base: base)
    }
    /// From UTF-16 code units; unpaired surrogates become U+FFFD.
    nonisolated static func parse(utf16 input: [UInt16], base: WHATWGURL? = nil) -> WHATWGURL? {
        WHATWGURL.parse(input: scalars(fromUTF16: input), base: base)
    }
    nonisolated static func scalars(fromUTF16 u: [UInt16]) -> [UInt32] {
        var out: [UInt32] = []; out.reserveCapacity(u.count)
        var i = 0
        while i < u.count {
            let c = u[i]
            if c >= 0xD800 && c <= 0xDBFF, i + 1 < u.count, u[i + 1] >= 0xDC00 && u[i + 1] <= 0xDFFF {
                out.append(0x10000 + ((UInt32(c) - 0xD800) << 10) + (UInt32(u[i + 1]) - 0xDC00)); i += 2; continue
            }
            out.append(c >= 0xD800 && c <= 0xDFFF ? 0xFFFD : UInt32(c)); i += 1
        }
        return out
    }
    nonisolated static func canParse(_ input: String, base: String? = nil) -> Bool { parse(input, base: base) != nil }

    nonisolated static func parse(input: [UInt32], base: WHATWGURL?) -> WHATWGURL? {
        var url = WHATWGURL()
        return basicParse(input, base: base, url: &url, stateOverride: nil) ? url : nil
    }

    // MARK: Serialization

    nonisolated var href: String { serialize(excludeFragment: false) }

    nonisolated func serialize(excludeFragment: Bool) -> String {
        var out = scheme + ":"
        if let host {
            out += "//"
            if includesCredentials {
                out += username
                if !password.isEmpty { out += ":" + password }
                out += "@"
            }
            out += host.serialized
            if let port { out += ":" + String(port) }
        } else if case .list(let l) = path, l.count > 1, l[0].isEmpty {
            out += "/."
        }
        out += pathname
        if let query { out += "?" + query }
        if !excludeFragment, let fragment { out += "#" + fragment }
        return out
    }

    nonisolated var pathname: String {
        switch path {
        case .opaque(let s): return s
        case .list(let l):
            var s = ""
            for seg in l { s += "/" + seg }
            return s
        }
    }

    // MARK: URL-interface getters

    nonisolated var protocolGetter: String { scheme + ":" }
    nonisolated var hostGetter: String {
        guard let host else { return "" }
        if let port { return host.serialized + ":" + String(port) }
        return host.serialized
    }
    nonisolated var hostnameGetter: String { host?.serialized ?? "" }
    nonisolated var portGetter: String { port.map(String.init) ?? "" }
    nonisolated var search: String { (query == nil || query!.isEmpty) ? "" : "?" + query! }
    nonisolated var hash: String { (fragment == nil || fragment!.isEmpty) ? "" : "#" + fragment! }

    /// The serialized origin; "null" for opaque origins.
    nonisolated var origin: String {
        switch scheme {
        case "http", "https", "ws", "wss", "ftp":
            return scheme + "://" + hostGetter
        case "blob":
            if case .opaque(let p) = path, let inner = WHATWGURL.parse(p, base: nil as WHATWGURL?),
               inner.scheme == "http" || inner.scheme == "https" { return inner.origin }
            return "null"
        default: return "null"
        }
    }

    // MARK: URL-interface setters (each returns without change on the spec's early-outs)

    nonisolated mutating func setHref(_ v: String) -> Bool {
        guard let n = WHATWGURL.parse(v, base: nil as WHATWGURL?) else { return false }
        self = n; return true
    }
    nonisolated mutating func setProtocol(_ v: String) {
        var u = self
        if WHATWGURL.basicParse(WHATWGURL.sc(v + ":"), base: nil, url: &u, stateOverride: .schemeStart) { self = u }
    }
    nonisolated mutating func setUsername(_ v: String) {
        if cannotHaveCredentialsOrPort { return }
        username = WHATWGURL.encode(v, .userinfo)
    }
    nonisolated mutating func setPassword(_ v: String) {
        if cannotHaveCredentialsOrPort { return }
        password = WHATWGURL.encode(v, .userinfo)
    }
    nonisolated mutating func setHost(_ v: String) {
        if hasOpaquePath { return }
        var u = self
        if WHATWGURL.basicParse(WHATWGURL.sc(v), base: nil, url: &u, stateOverride: .host) { self = u }
    }
    nonisolated mutating func setHostname(_ v: String) {
        if hasOpaquePath { return }
        var u = self
        if WHATWGURL.basicParse(WHATWGURL.sc(v), base: nil, url: &u, stateOverride: .hostname) { self = u }
    }
    nonisolated mutating func setPort(_ v: String) {
        if cannotHaveCredentialsOrPort { return }
        if v.isEmpty { port = nil; return }
        var u = self
        if WHATWGURL.basicParse(WHATWGURL.sc(v), base: nil, url: &u, stateOverride: .port) { self = u }
    }
    nonisolated mutating func setPathname(_ v: String) {
        if hasOpaquePath { return }
        var u = self
        u.path = .list([])
        if WHATWGURL.basicParse(WHATWGURL.sc(v), base: nil, url: &u, stateOverride: .pathStart) { self = u }
    }
    nonisolated mutating func setSearch(_ v: String) {
        if v.isEmpty { query = nil; stripTrailingSpacesFromOpaquePath(); return }
        var s = WHATWGURL.sc(v)
        if s.first == 0x3F { s.removeFirst() }
        var u = self
        u.query = ""
        if WHATWGURL.basicParse(s, base: nil, url: &u, stateOverride: .query) { self = u }
    }
    nonisolated mutating func setHash(_ v: String) {
        if v.isEmpty { fragment = nil; stripTrailingSpacesFromOpaquePath(); return }
        var s = WHATWGURL.sc(v)
        if s.first == 0x23 { s.removeFirst() }
        var u = self
        u.fragment = ""
        if WHATWGURL.basicParse(s, base: nil, url: &u, stateOverride: .fragment) { self = u }
    }
    nonisolated mutating func stripTrailingSpacesFromOpaquePath() {
        guard case .opaque(var s) = path, fragment == nil, query == nil else { return }
        while s.hasSuffix(" ") { s.removeLast() }
        path = .opaque(s)
    }

    nonisolated static func sc(_ s: String) -> [UInt32] { s.unicodeScalars.map { $0.value } }

    // MARK: Percent encoding / decoding

    nonisolated static func appendEncoded(_ cp: UInt32, _ set: WHATWGEncodeSet, to out: inout String) {
        if cp < 0x80 && !set.contains(cp) { out.unicodeScalars.append(Unicode.Scalar(cp)!); return }
        var buf = [UInt8](); buf.reserveCapacity(4)
        let sc = Unicode.Scalar(cp) ?? Unicode.Scalar(0xFFFD)!
        buf.append(contentsOf: Array(String(sc).utf8))
        for b in buf { out.unicodeScalars.append("%"); out.unicodeScalars.append(Unicode.Scalar(hexUpper[Int(b >> 4)])); out.unicodeScalars.append(Unicode.Scalar(hexUpper[Int(b & 15)])) }
    }
    /// UTF-8 percent-encode a whole string with a set.
    nonisolated static func encode(_ s: String, _ set: WHATWGEncodeSet) -> String {
        var out = ""
        for u in s.unicodeScalars { appendEncoded(u.value, set, to: &out) }
        return out
    }
    nonisolated static func hexVal(_ c: UInt8) -> Int {
        switch c {
        case 0x30...0x39: return Int(c) - 0x30
        case 0x41...0x46: return Int(c) - 0x41 + 10
        case 0x61...0x66: return Int(c) - 0x61 + 10
        default: return -1
        }
    }
    nonisolated static func percentDecode(_ bytes: [UInt8]) -> [UInt8] {
        var out = [UInt8](); out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x25, i + 2 < bytes.count,
               hexVal(bytes[i + 1]) >= 0, hexVal(bytes[i + 2]) >= 0 {
                out.append(UInt8(hexVal(bytes[i + 1]) * 16 + hexVal(bytes[i + 2]))); i += 3
            } else { out.append(b); i += 1 }
        }
        return out
    }
    nonisolated static func percentDecodeToString(_ s: String) -> String {
        String(decoding: percentDecode(Array(s.utf8)), as: UTF8.self)
    }

    // MARK: Basic URL parser

    nonisolated enum State {
        case schemeStart, scheme, noScheme, specialRelativeOrAuthority, pathOrAuthority, relative, relativeSlash
        case specialAuthoritySlashes, specialAuthorityIgnoreSlashes, authority, host, hostname, port
        case file, fileSlash, fileHost, pathStart, path, opaquePath, query, fragment
    }

    nonisolated static func isAlpha(_ c: UInt32) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
    nonisolated static func isDigit(_ c: UInt32) -> Bool { c >= 0x30 && c <= 0x39 }
    nonisolated static func isHex(_ c: UInt32) -> Bool { isDigit(c) || (c >= 0x41 && c <= 0x46) || (c >= 0x61 && c <= 0x66) }
    nonisolated static func lower(_ c: UInt32) -> UInt32 { (c >= 0x41 && c <= 0x5A) ? c + 32 : c }

    nonisolated static func isWindowsDriveLetter(_ s: String) -> Bool {
        let u = Array(s.unicodeScalars)
        return u.count == 2 && isAlpha(u[0].value) && (u[1] == ":" || u[1] == "|")
    }
    nonisolated static func isNormalizedWindowsDriveLetter(_ s: String) -> Bool {
        let u = Array(s.unicodeScalars)
        return u.count == 2 && isAlpha(u[0].value) && u[1] == ":"
    }
    nonisolated static func startsWithWindowsDriveLetter(_ c: [UInt32], _ p: Int) -> Bool {
        guard c.count - p >= 2, isAlpha(c[p]), c[p + 1] == 0x3A || c[p + 1] == 0x7C else { return false }
        if c.count - p == 2 { return true }
        let t = c[p + 2]
        return t == 0x2F || t == 0x5C || t == 0x3F || t == 0x23
    }
    nonisolated static func isSingleDot(_ s: String) -> Bool { s == "." || s.lowercased() == "%2e" }
    nonisolated static func isDoubleDot(_ s: String) -> Bool {
        switch s.lowercased() { case "..", ".%2e", "%2e.", "%2e%2e": return true; default: return false }
    }

    nonisolated mutating func shortenPath() {
        guard case .list(var l) = path else { return }
        if scheme == "file", l.count == 1, WHATWGURL.isNormalizedWindowsDriveLetter(l[0]) { return }
        if !l.isEmpty { l.removeLast() }
        path = .list(l)
    }
    nonisolated mutating func appendSegment(_ s: String) {
        if case .list(var l) = path { l.append(s); path = .list(l) }
    }

    /// Returns false on failure. With a state override, "return" cases return true.
    nonisolated static func basicParse(_ inputIn: [UInt32], base: WHATWGURL?, url: inout WHATWGURL, stateOverride: State?) -> Bool {
        var input = inputIn
        if stateOverride == nil {
            var s = 0, e = input.count
            while s < e && input[s] <= 0x20 { s += 1 }
            while e > s && input[e - 1] <= 0x20 { e -= 1 }
            if s != 0 || e != input.count { input = Array(input[s..<e]) }
        }
        if input.contains(where: { $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }) {
            input.removeAll(where: { $0 == 0x09 || $0 == 0x0A || $0 == 0x0D })
        }
        var state = stateOverride ?? .schemeStart
        var buffer = ""
        var atSignSeen = false, insideBrackets = false, passwordTokenSeen = false
        var pointer = 0
        let n = input.count
        let ov = stateOverride != nil

        func remainingStarts(_ ch: UInt32) -> Bool { pointer + 1 < n && input[pointer + 1] == ch }

        while true {
            let eof = pointer >= n
            let c: UInt32 = eof ? 0 : input[pointer]
            let isSlash = !eof && c == 0x2F
            let isBack = !eof && c == 0x5C

            switch state {
            case .schemeStart:
                if !eof && isAlpha(c) { buffer.unicodeScalars.append(Unicode.Scalar(lower(c))!); state = .scheme }
                else if !ov { state = .noScheme; pointer -= 1 }
                else { return false }

            case .scheme:
                if !eof && (isAlpha(c) || isDigit(c) || c == 0x2B || c == 0x2D || c == 0x2E) {
                    buffer.unicodeScalars.append(Unicode.Scalar(lower(c))!)
                } else if !eof && c == 0x3A {
                    if ov {
                        if isSpecialScheme(url.scheme) != isSpecialScheme(buffer) { return true }
                        if (url.includesCredentials || url.port != nil) && buffer == "file" { return true }
                        if url.scheme == "file" && url.host == .empty { return true }
                    }
                    url.scheme = buffer
                    if ov {
                        if url.port == defaultPort(url.scheme) { url.port = nil }
                        return true
                    }
                    buffer = ""
                    if url.scheme == "file" { state = .file }
                    else if url.isSpecial, let b = base, b.scheme == url.scheme { state = .specialRelativeOrAuthority }
                    else if url.isSpecial { state = .specialAuthoritySlashes }
                    else if remainingStarts(0x2F) { state = .pathOrAuthority; pointer += 1 }
                    else { url.path = .opaque(""); state = .opaquePath }
                } else if !ov {
                    buffer = ""; state = .noScheme; pointer = -1
                } else { return false }

            case .noScheme:
                guard let b = base else { return false }
                if b.hasOpaquePath && (eof || c != 0x23) { return false }
                if b.hasOpaquePath && c == 0x23 {
                    url.scheme = b.scheme; url.path = b.path; url.query = b.query; url.fragment = ""; state = .fragment
                } else if b.scheme != "file" { state = .relative; pointer -= 1 }
                else { state = .file; pointer -= 1 }

            case .specialRelativeOrAuthority:
                if isSlash && remainingStarts(0x2F) { state = .specialAuthorityIgnoreSlashes; pointer += 1 }
                else { state = .relative; pointer -= 1 }

            case .pathOrAuthority:
                if isSlash { state = .authority } else { state = .path; pointer -= 1 }

            case .relative:
                let b = base!
                url.scheme = b.scheme
                if isSlash { state = .relativeSlash }
                else if url.isSpecial && isBack { state = .relativeSlash }
                else {
                    url.username = b.username; url.password = b.password; url.host = b.host; url.port = b.port
                    url.path = b.path; url.query = b.query
                    if !eof && c == 0x3F { url.query = ""; state = .query }
                    else if !eof && c == 0x23 { url.fragment = ""; state = .fragment }
                    else if !eof { url.query = nil; url.shortenPath(); state = .path; pointer -= 1 }
                }

            case .relativeSlash:
                if url.isSpecial && (isSlash || isBack) { state = .specialAuthorityIgnoreSlashes }
                else if isSlash { state = .authority }
                else {
                    let b = base!
                    url.username = b.username; url.password = b.password; url.host = b.host; url.port = b.port
                    state = .path; pointer -= 1
                }

            case .specialAuthoritySlashes:
                if isSlash && remainingStarts(0x2F) { state = .specialAuthorityIgnoreSlashes; pointer += 1 }
                else { state = .specialAuthorityIgnoreSlashes; pointer -= 1 }

            case .specialAuthorityIgnoreSlashes:
                if !(isSlash || isBack) { state = .authority; pointer -= 1 }

            case .authority:
                if !eof && c == 0x40 {
                    if atSignSeen { buffer = "%40" + buffer }
                    atSignSeen = true
                    for u in buffer.unicodeScalars {
                        if u == ":" && !passwordTokenSeen { passwordTokenSeen = true; continue }
                        if passwordTokenSeen { appendEncoded(u.value, .userinfo, to: &url.password) }
                        else { appendEncoded(u.value, .userinfo, to: &url.username) }
                    }
                    buffer = ""
                } else if eof || isSlash || c == 0x3F || c == 0x23 || (url.isSpecial && isBack) {
                    if atSignSeen && buffer.isEmpty { return false }
                    pointer -= buffer.unicodeScalars.count + 1
                    buffer = ""; state = .host
                } else { buffer.unicodeScalars.append(Unicode.Scalar(c) ?? "\u{FFFD}") }

            case .host, .hostname:
                if ov && url.scheme == "file" { pointer -= 1; state = .fileHost }
                else if !eof && c == 0x3A && !insideBrackets {
                    if buffer.isEmpty { return false }
                    if ov && state == .hostname { return true }
                    guard let h = parseHost(buffer, isOpaque: !url.isSpecial) else { return false }
                    url.host = h; buffer = ""; state = .port
                } else if eof || isSlash || c == 0x3F || c == 0x23 || (url.isSpecial && isBack) {
                    pointer -= 1
                    if url.isSpecial && buffer.isEmpty { return false }
                    else if ov && buffer.isEmpty && (url.includesCredentials || url.port != nil) { return true }
                    guard let h = parseHost(buffer, isOpaque: !url.isSpecial) else { return false }
                    url.host = h; buffer = ""; state = .pathStart
                    if ov { return true }
                } else {
                    if c == 0x5B { insideBrackets = true }
                    if c == 0x5D { insideBrackets = false }
                    buffer.unicodeScalars.append(Unicode.Scalar(c) ?? "\u{FFFD}")
                }

            case .port:
                if !eof && isDigit(c) {
                    buffer.unicodeScalars.append(Unicode.Scalar(c)!)
                } else if eof || isSlash || c == 0x3F || c == 0x23 || (url.isSpecial && isBack) || ov {
                    if !buffer.isEmpty {
                        var v = 0
                        for ch in buffer.utf8 { v = v * 10 + Int(ch - 0x30); if v > 65535 { return false } }
                        url.port = (defaultPort(url.scheme) == v) ? nil : v
                        buffer = ""
                        if ov { return true }
                    }
                    if ov { return false }
                    state = .pathStart; pointer -= 1
                } else { return false }

            case .file:
                url.scheme = "file"; url.host = .empty
                if isSlash || isBack { state = .fileSlash }
                else if let b = base, b.scheme == "file" {
                    url.host = b.host; url.path = b.path; url.query = b.query
                    if !eof && c == 0x3F { url.query = ""; state = .query }
                    else if !eof && c == 0x23 { url.fragment = ""; state = .fragment }
                    else if !eof {
                        url.query = nil
                        if !startsWithWindowsDriveLetter(input, pointer) { url.shortenPath() }
                        else { url.path = .list([]) }
                        state = .path; pointer -= 1
                    }
                } else { state = .path; pointer -= 1 }

            case .fileSlash:
                if isSlash || isBack { state = .fileHost }
                else {
                    if let b = base, b.scheme == "file" {
                        url.host = b.host
                        if !startsWithWindowsDriveLetter(input, pointer), case .list(let bl) = b.path,
                           let f = bl.first, isNormalizedWindowsDriveLetter(f) {
                            url.appendSegment(f)
                        }
                    }
                    state = .path; pointer -= 1
                }

            case .fileHost:
                if eof || isSlash || isBack || c == 0x3F || c == 0x23 {
                    pointer -= 1
                    if !ov && isWindowsDriveLetter(buffer) { state = .path }
                    else if buffer.isEmpty {
                        url.host = .empty
                        if ov { return true }
                        state = .pathStart
                    } else {
                        guard var h = parseHost(buffer, isOpaque: !url.isSpecial) else { return false }
                        if h == .domain("localhost") { h = .empty }
                        url.host = h
                        if ov { return true }
                        buffer = ""; state = .pathStart
                    }
                } else { buffer.unicodeScalars.append(Unicode.Scalar(c) ?? "\u{FFFD}") }

            case .pathStart:
                if url.isSpecial {
                    state = .path
                    if !isSlash && !isBack { pointer -= 1 }
                } else if !ov && !eof && c == 0x3F { url.query = ""; state = .query }
                else if !ov && !eof && c == 0x23 { url.fragment = ""; state = .fragment }
                else if !eof { state = .path; if !isSlash { pointer -= 1 } }
                else if ov && url.host == nil { url.appendSegment("") }

            case .path:
                if eof || isSlash || (url.isSpecial && isBack) || (!ov && (c == 0x3F || c == 0x23)) {
                    let slashLike = isSlash || (url.isSpecial && isBack)
                    if isDoubleDot(buffer) {
                        url.shortenPath()
                        if !slashLike { url.appendSegment("") }
                    } else if isSingleDot(buffer) && !slashLike {
                        url.appendSegment("")
                    } else if !isSingleDot(buffer) {
                        if url.scheme == "file", case .list(let l) = url.path, l.isEmpty, isWindowsDriveLetter(buffer) {
                            var u = Array(buffer.unicodeScalars); u[1] = ":"
                            buffer = String(String.UnicodeScalarView(u))
                        }
                        url.appendSegment(buffer)
                    }
                    buffer = ""
                    if !eof && c == 0x3F { url.query = ""; state = .query }
                    if !eof && c == 0x23 { url.fragment = ""; state = .fragment }
                } else { appendEncoded(c, .path, to: &buffer) }

            case .opaquePath:
                if !eof && c == 0x3F { url.query = ""; state = .query }
                else if !eof && c == 0x23 { url.fragment = ""; state = .fragment }
                else if !eof, case .opaque(var s) = url.path {
                    // URL Standard (2024): a space followed by "?" or "#" is "%20", so the path's trailing space
                    // survives a later query/fragment removal (WebKit: "data:text/plain,hi  ?x" -> "hi %20?x").
                    if c == 0x20, pointer + 1 < n, input[pointer + 1] == 0x3F || input[pointer + 1] == 0x23 { s += "%20" }
                    else { appendEncoded(c, .c0Control, to: &s) }
                    url.path = .opaque(s)
                }

            case .query:
                if (!ov && !eof && c == 0x23) || eof {
                    let set: WHATWGEncodeSet = url.isSpecial ? .specialQuery : .query
                    var q = url.query ?? ""
                    for u in buffer.unicodeScalars { appendEncoded(u.value, set, to: &q) }
                    url.query = q
                    buffer = ""
                    if !eof && c == 0x23 { url.fragment = ""; state = .fragment }
                } else if !eof { buffer.unicodeScalars.append(Unicode.Scalar(c) ?? "\u{FFFD}") }

            case .fragment:
                if !eof { var f = url.fragment ?? ""; appendEncoded(c, .fragment, to: &f); url.fragment = f }
            }
            if pointer >= n { break }
            pointer += 1
        }
        return true
    }

    // MARK: Host parsing

    nonisolated static func isForbiddenHost(_ c: UInt32) -> Bool {
        switch c {
        case 0, 9, 0xA, 0xD, 0x20, 0x23, 0x2F, 0x3A, 0x3C, 0x3E, 0x3F, 0x40, 0x5B, 0x5C, 0x5D, 0x5E, 0x7C: return true
        default: return false
        }
    }
    nonisolated static func isForbiddenDomain(_ c: UInt32) -> Bool {
        isForbiddenHost(c) || c <= 0x1F || c == 0x25 || c == 0x7F
    }

    nonisolated static func parseHost(_ input: String, isOpaque: Bool) -> WHATWGHost? {
        let u = input.unicodeScalars.map { $0.value }
        if u.first == 0x5B {
            guard u.last == 0x5D, u.count >= 2 else { return nil }
            guard let p = parseIPv6(Array(u[1..<(u.count - 1)])) else { return nil }
            return .ipv6(p)
        }
        if isOpaque {
            for c in u where isForbiddenHost(c) { return nil }
            return .opaque(encode(input, .c0Control))
        }
        let domain = percentDecodeToString(input)
        guard let ascii = domainToASCII(domain) else { return nil }
        for c in ascii.unicodeScalars where isForbiddenDomain(c.value) { return nil }
        if endsInANumber(ascii) {
            guard let v = parseIPv4(ascii) else { return nil }
            return .ipv4(v)
        }
        return .domain(ascii)
    }

    nonisolated static func endsInANumber(_ s: String) -> Bool {
        var parts = s.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "" { if parts.count == 1 { return false }; parts.removeLast() }
        guard let last = parts.last, !last.isEmpty else { return false }
        if last.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) { return true }
        return parseIPv4Number(last) != nil
    }

    /// nil = failure. Saturates huge values (callers only compare against small bounds).
    nonisolated static func parseIPv4Number(_ sIn: String) -> UInt64? {
        var s = Substring(sIn)
        if s.isEmpty { return nil }
        var radix: UInt64 = 10
        if s.count >= 2, s.hasPrefix("0x") || s.hasPrefix("0X") { s = s.dropFirst(2); radix = 16 }
        else if s.count >= 2, s.hasPrefix("0") { s = s.dropFirst(1); radix = 8 }
        if s.isEmpty { return 0 }
        var v: UInt64 = 0
        for b in s.utf8 {
            let d = hexVal(b)
            if d < 0 || UInt64(d) >= radix { return nil }
            v = v &* radix &+ UInt64(d)
            if v > (1 << 40) { v = 1 << 40 }   // saturate; cannot be undone by later digits
        }
        return v
    }

    nonisolated static func parseIPv4(_ s: String) -> UInt32? {
        var parts = s.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "", parts.count > 1 { parts.removeLast() }
        if parts.count > 4 { return nil }
        var nums: [UInt64] = []
        for p in parts { guard let v = parseIPv4Number(p) else { return nil }; nums.append(v) }
        for v in nums.dropLast() where v > 255 { return nil }
        var limit: UInt64 = 1; for _ in 0..<(5 - nums.count) { limit *= 256 }
        if nums.last! >= limit { return nil }
        var ipv4 = nums.last!
        for (i, v) in nums.dropLast().enumerated() {
            var m: UInt64 = 1; for _ in 0..<(3 - i) { m *= 256 }
            ipv4 += v * m
        }
        return UInt32(ipv4)
    }

    nonisolated static func parseIPv6(_ c: [UInt32]) -> [UInt16]? {
        var address = [UInt16](repeating: 0, count: 8)
        var pieceIndex = 0
        var compress: Int? = nil
        var p = 0
        func cur() -> UInt32? { p < c.count ? c[p] : nil }
        if cur() == 0x3A {
            guard p + 1 < c.count, c[p + 1] == 0x3A else { return nil }
            p += 2; pieceIndex += 1; compress = pieceIndex
        }
        while let ch = cur() {
            if pieceIndex == 8 { return nil }
            if ch == 0x3A {
                if compress != nil { return nil }
                p += 1; pieceIndex += 1; compress = pieceIndex; continue
            }
            var value: UInt32 = 0, length = 0
            while length < 4, let h = cur(), isHex(h) {
                value = value * 16 + UInt32(hexVal(UInt8(h))); p += 1; length += 1
            }
            if cur() == 0x2E {
                if length == 0 { return nil }
                p -= length
                if pieceIndex > 6 { return nil }
                var numbersSeen = 0
                while cur() != nil {
                    var piece: Int? = nil
                    if numbersSeen > 0 {
                        if cur() == 0x2E && numbersSeen < 4 { p += 1 } else { return nil }
                    }
                    guard let d0 = cur(), isDigit(d0) else { return nil }
                    while let d = cur(), isDigit(d) {
                        let num = Int(d - 0x30)
                        if piece == nil { piece = num }
                        else if piece == 0 { return nil }
                        else { piece = piece! * 10 + num }
                        if piece! > 255 { return nil }
                        p += 1
                    }
                    address[pieceIndex] = address[pieceIndex] &* 0x100 &+ UInt16(piece!)
                    numbersSeen += 1
                    if numbersSeen == 2 || numbersSeen == 4 { pieceIndex += 1 }
                }
                if numbersSeen != 4 { return nil }
                break
            } else if cur() == 0x3A {
                p += 1
                if cur() == nil { return nil }
            } else if cur() != nil { return nil }
            address[pieceIndex] = UInt16(value)
            pieceIndex += 1
        }
        if let compress {
            var swaps = pieceIndex - compress
            pieceIndex = 7
            while pieceIndex != 0 && swaps > 0 {
                address.swapAt(pieceIndex, compress + swaps - 1)
                pieceIndex -= 1; swaps -= 1
            }
        } else if pieceIndex != 8 { return nil }
        return address
    }

    nonisolated static func serializeIPv6(_ a: [UInt16]) -> String {
        // first longest run of zero pieces with length > 1
        var best = -1, bestLen = 0, i = 0
        while i < 8 {
            if a[i] == 0 {
                var j = i; while j < 8 && a[j] == 0 { j += 1 }
                if j - i > bestLen { best = i; bestLen = j - i }
                i = j
            } else { i += 1 }
        }
        if bestLen < 2 { best = -1 }
        var out = "", ignore0 = false
        for k in 0..<8 {
            if ignore0 && a[k] == 0 { continue } else if ignore0 { ignore0 = false }
            if best == k { out += k == 0 ? "::" : ":"; ignore0 = true; continue }
            out += String(a[k], radix: 16)
            if k != 7 { out += ":" }
        }
        return out
    }

    // MARK: IDNA (minimal UTS #46 ToASCII, see file header)

    /// Domain to ASCII (beStrict=false). nil = failure.
    nonisolated static func domainToASCII(_ domain: String) -> String? {
        var allASCII = true
        for b in domain.utf8 where b >= 0x80 { allASCII = false; break }
        var mapped: String
        if allASCII { mapped = domain.lowercased() }
        else {
            var s = domain.precomposedStringWithCompatibilityMapping.lowercased().precomposedStringWithCompatibilityMapping
            var v = String.UnicodeScalarView()
            for u in s.unicodeScalars {
                switch u.value {
                case 0xAD, 0x200B, 0x2060, 0xFEFF, 0x180B...0x180D, 0xFE00...0xFE0F: continue   // ignorable: deleted
                case 0x3002, 0xFF0E, 0xFF61: v.append(".")
                default: v.append(u)
                }
            }
            s = String(v)
            mapped = s
        }
        var labels: [String] = []
        for label in mapped.split(separator: ".", omittingEmptySubsequences: false) {
            var l = String(label)
            if l.unicodeScalars.contains(where: { $0.value >= 0x80 }) {
                guard let enc = punycodeEncode(l.unicodeScalars.map { $0.value }) else { return nil }
                l = "xn--" + enc
            } else if l.hasPrefix("xn--") {
                // validate: must decode, decode to something non-ASCII and stable under mapping
                let body = String(l.dropFirst(4))
                guard let dec = punycodeDecode(body), !dec.isEmpty,
                      dec.contains(where: { $0 >= 0x80 }) else { return nil }
                var sv = String.UnicodeScalarView()
                for d in dec { guard let u = Unicode.Scalar(d) else { return nil }; sv.append(u) }
                let ds = String(sv)
                if ds.precomposedStringWithCompatibilityMapping.lowercased() != ds { return nil }
            }
            labels.append(l)
        }
        let out = labels.joined(separator: ".")
        return out.isEmpty ? nil : out
    }

    // MARK: Punycode (RFC 3492)

    nonisolated static func punyAdapt(_ deltaIn: Int, _ numPoints: Int, _ first: Bool) -> Int {
        var delta = first ? deltaIn / 700 : deltaIn / 2
        delta += delta / numPoints
        var k = 0
        while delta > ((36 - 1) * 26) / 2 { delta /= 35; k += 36 }
        return k + (36 * delta) / (delta + 38)
    }
    nonisolated static func punyDigit(_ d: Int) -> UInt8 { d < 26 ? UInt8(0x61 + d) : UInt8(0x30 + d - 26) }

    nonisolated static func punycodeEncode(_ input: [UInt32]) -> String? {
        var out = [UInt8]()
        for c in input where c < 0x80 { out.append(UInt8(c)) }
        let b = out.count
        var h = b
        if b > 0 { out.append(0x2D) }
        var n = 128, delta = 0, bias = 72
        while h < input.count {
            var m = UInt32.max
            for c in input where Int(c) >= n && c < m { m = c }
            let (d1, o1) = (Int(m) - n).multipliedReportingOverflow(by: h + 1)
            if o1 { return nil }
            let (d2, o2) = delta.addingReportingOverflow(d1)
            if o2 { return nil }
            delta = d2; n = Int(m)
            for c in input {
                if Int(c) < n { delta += 1; if delta < 0 { return nil } }
                if Int(c) == n {
                    var q = delta, k = 36
                    while true {
                        let t = k <= bias ? 1 : (k >= bias + 26 ? 26 : k - bias)
                        if q < t { break }
                        out.append(punyDigit(t + (q - t) % (36 - t)))
                        q = (q - t) / (36 - t); k += 36
                    }
                    out.append(punyDigit(q))
                    bias = punyAdapt(delta, h + 1, h == b)
                    delta = 0; h += 1
                }
            }
            delta += 1; n += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    nonisolated static func punycodeDecode(_ s: String) -> [UInt32]? {
        let bytes = Array(s.utf8)
        var out: [UInt32] = []
        var start = 0
        if let dash = bytes.lastIndex(of: 0x2D) {
            for b in bytes[0..<dash] { if b >= 0x80 { return nil }; out.append(UInt32(b)) }
            start = dash + 1
        }
        var n = 128, i = 0, bias = 72
        var p = start
        while p < bytes.count {
            let oldi = i
            var w = 1, k = 36
            while true {
                if p >= bytes.count { return nil }
                let ch = bytes[p]; p += 1
                let digit: Int
                if ch >= 0x30 && ch <= 0x39 { digit = Int(ch) - 0x30 + 26 }
                else if ch >= 0x41 && ch <= 0x5A { digit = Int(ch) - 0x41 }
                else if ch >= 0x61 && ch <= 0x7A { digit = Int(ch) - 0x61 }
                else { return nil }
                let (dw, o1) = digit.multipliedReportingOverflow(by: w); if o1 { return nil }
                let (ni, o2) = i.addingReportingOverflow(dw); if o2 { return nil }
                i = ni
                let t = k <= bias ? 1 : (k >= bias + 26 ? 26 : k - bias)
                if digit < t { break }
                let (nw, o3) = w.multipliedReportingOverflow(by: 36 - t); if o3 { return nil }
                w = nw; k += 36
            }
            bias = punyAdapt(i - oldi, out.count + 1, oldi == 0)
            n += i / (out.count + 1)
            i %= (out.count + 1)
            if n > 0x10FFFF || (n >= 0xD800 && n <= 0xDFFF) { return nil }
            out.insert(UInt32(n), at: i)
            i += 1
        }
        return out
    }

    // MARK: application/x-www-form-urlencoded (shared with URLSearchParams, BRG-05b)

    nonisolated static func formURLEncodedParse(_ input: [UInt8]) -> [(String, String)] {
        var out: [(String, String)] = []
        for seq in input.split(separator: 0x26, omittingEmptySubsequences: true) {
            var name: ArraySlice<UInt8>, value: ArraySlice<UInt8>
            if let eq = seq.firstIndex(of: 0x3D) { name = seq[seq.startIndex..<eq]; value = seq[(eq + 1)...] }
            else { name = seq; value = [] }
            func dec(_ s: ArraySlice<UInt8>) -> String {
                String(decoding: percentDecode(s.map { $0 == 0x2B ? 0x20 : $0 }), as: UTF8.self)
            }
            out.append((dec(name), dec(value)))
        }
        return out
    }
    nonisolated static func formURLEncodedSerialize(_ pairs: [(String, String)]) -> String {
        func enc(_ part: String, _ out: inout String) {
            for u in part.unicodeScalars {
                if u == " " { out += "+" } else { appendEncoded(u.value, .formURLEncoded, to: &out) }
            }
        }
        var out = ""
        for (i, (k, v)) in pairs.enumerated() {
            if i > 0 { out += "&" }
            enc(k, &out); out += "="; enc(v, &out)
        }
        return out
    }
}
