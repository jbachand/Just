// TokenList.swift (DOM-10)
//
// DOMTokenList (DOM §7.1) as pure logic over one element's attribute (`class` -> classList, `rel` -> relList,
// `sandbox`, `headers`, `itemprop`, `ping`, `for`, ...). A `JustTokenList` is a value (node + attribute atom);
// it keeps no state of its own, so a wrapper can be recreated at will and the list is always live: every op
// reads the attribute's current string.
//
//  * ordered set parse: ASCII-whitespace split (space, TAB, LF, FF, CR), duplicates dropped, first wins.
//  * update steps: if the attribute is absent and the set is empty, nothing is written; otherwise the set is
//    serialised (joined by one space) and stored as the attribute (through `writer` when the host wires DOM-06's
//    mutation path, else `arena.setAttr`).
//  * validation (add/remove/toggle/replace/supports arguments): "" -> SyntaxError, token with ASCII whitespace
//    -> InvalidCharacterError, checked per token in argument order before any change; texts as WebKit's.
//  * `contains` on the `class` attribute compares interned atoms through the arena's cached class atoms (no
//    allocation); other attributes compare code units.
//  * `item(i)` / `length` give the index view; `value` is the attribute text (or "" when absent); setting
//    `value` stores the string verbatim (the attribute setter).
//
// Strings returned are +1 `JustDOMStr`. Arguments are borrowed. Errors are thrown as `JustTokenListError`
// carrying the DOMException name and message for the binding layer.

import Foundation

nonisolated struct JustTokenListError: Error, Equatable {
    enum Kind { case syntax, invalidCharacter, type }
    let kind: Kind
    let message: String
    /// DOMException name ("SyntaxError", "InvalidCharacterError") or "TypeError".
    var name: String {
        switch kind { case .syntax: return "SyntaxError"; case .invalidCharacter: return "InvalidCharacterError"; case .type: return "TypeError" }
    }
}

nonisolated struct JustTokenList {
    let node: JustNodeRef
    let attr: UInt32
    let writer: JustAttrWriter?
    let writerCtx: UnsafeMutableRawPointer?

    init(node: JustNodeRef, attribute: UInt32, writer: JustAttrWriter? = nil, writerCtx: UnsafeMutableRawPointer? = nil) {
        self.node = node; self.attr = attribute; self.writer = writer; self.writerCtx = writerCtx
    }
    /// `element.classList`.
    init(classOf node: JustNodeRef, writer: JustAttrWriter? = nil, writerCtx: UnsafeMutableRawPointer? = nil) {
        self.init(node: node, attribute: node.arena.wk.class, writer: writer, writerCtx: writerCtx)
    }

    private var arena: JustArena { node.arena }
    private var isClass: Bool { attr == arena.wk.class }

    @inline(__always) static func isWS(_ u: UInt16) -> Bool { u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0C || u == 0x0D }

    // MARK: ordered set

    /// A token: a range of a source string.
    private struct Tok { var src: JustDOMStr; var start: Int; var len: Int }

    private static func same(_ a: Tok, _ b: Tok) -> Bool {
        guard a.len == b.len else { return false }
        for k in 0..<a.len where a.src.unit(a.start + k) != b.src.unit(b.start + k) { return false }
        return true
    }
    private static func same(_ a: Tok, _ s: JustDOMStr) -> Bool { same(a, Tok(src: s, start: 0, len: s.count)) }

    /// The current ordered set of tokens (ranges into the attribute string; valid until it changes).
    private func tokens() -> [Tok] {
        guard let v = node.attribute(attr) else { return [] }
        var out: [Tok] = []
        let n = v.count
        var i = 0
        while i < n {
            while i < n, Self.isWS(v.unit(i)) { i += 1 }
            let s = i
            while i < n, !Self.isWS(v.unit(i)) { i += 1 }
            if i > s {
                let t = Tok(src: v, start: s, len: i - s)
                if !out.contains(where: { Self.same($0, t) }) { out.append(t) }
            }
        }
        return out
    }

    private func tokenString(_ t: Tok) -> JustDOMStr {
        var u = [UInt16](); u.reserveCapacity(t.len)
        for k in 0..<t.len { u.append(t.src.unit(t.start + k)) }
        return u.withUnsafeBufferPointer { arena.string(utf16: $0) }
    }

    /// DOM "update steps".
    private func update(_ set: [Tok]) {
        if set.isEmpty && node.attribute(attr) == nil { return }
        var u = [UInt16]()
        for (i, t) in set.enumerated() {
            if i > 0 { u.append(0x20) }
            for k in 0..<t.len { u.append(t.src.unit(t.start + k)) }
        }
        let s = u.withUnsafeBufferPointer { arena.string(utf16: $0) }
        store(s)
        s.release()
    }

    private func store(_ s: JustDOMStr) {
        if let w = writer { w(writerCtx, UnsafeMutableRawPointer(node.p), attr, UnsafeMutableRawPointer(s.h)) }
        else { arena.setAttr(node, name: attr, value: s) }
    }

    private static func validate(_ t: JustDOMStr) throws {
        if t.count == 0 { throw JustTokenListError(kind: .syntax, message: "The token provided must not be empty.") }
        for i in 0..<t.count where isWS(t.unit(i)) {
            throw JustTokenListError(kind: .invalidCharacter,
                message: "The token provided ('\(t.toString())') contains HTML space characters, which are not valid in tokens.")
        }
    }

    // MARK: reads

    var length: Int {
        if isClass { return node.has(JustNodeFlag.hasClass) ? node.classTokens().count : 0 }
        return tokens().count
    }

    /// `item(index)`: +1 string or nil.
    func item(_ index: Int) -> JustDOMStr? {
        guard index >= 0 else { return nil }
        let t = tokens()
        return index < t.count ? tokenString(t[index]) : nil
    }

    /// `contains(token)` (no validation, per spec).
    func contains(_ token: JustDOMStr) -> Bool {
        if isClass {
            guard node.has(JustNodeFlag.hasClass) else { return false }
            return node.hasClass(token.intern(arena.sink))
        }
        for t in tokens() where Self.same(t, token) { return true }
        return false
    }

    /// `value` / `toString()`: the attribute text, "" when absent (+1).
    var value: JustDOMStr { node.attribute(attr)?.retain() ?? arena.string("") }

    /// The `value` setter: stores the string verbatim.
    func setValue(_ s: JustDOMStr) { store(s) }

    // MARK: mutations

    func add(_ args: [JustDOMStr]) throws {
        for a in args { try Self.validate(a) }
        var set = tokens()
        for a in args where !set.contains(where: { Self.same($0, a) }) { set.append(Tok(src: a, start: 0, len: a.count)) }
        update(set)
    }

    func remove(_ args: [JustDOMStr]) throws {
        for a in args { try Self.validate(a) }
        var set = tokens()
        set.removeAll { t in args.contains { Self.same(t, $0) } }
        update(set)
    }

    /// `toggle(token, force)`: returns whether the token is present afterwards.
    @discardableResult
    func toggle(_ token: JustDOMStr, force: Bool? = nil) throws -> Bool {
        try Self.validate(token)
        var set = tokens()
        if let i = set.firstIndex(where: { Self.same($0, token) }) {
            if force == nil || force == false { set.remove(at: i); update(set); return false }
            return true
        }
        if force == nil || force == true {
            set.append(Tok(src: token, start: 0, len: token.count)); update(set); return true
        }
        return false
    }

    /// `replace(token, newToken)`: false when `token` is not in the list.
    @discardableResult
    func replace(_ token: JustDOMStr, with new: JustDOMStr) throws -> Bool {
        try Self.validate(token); try Self.validate(new)
        var set = tokens()
        guard let i = set.firstIndex(where: { Self.same($0, token) }) else { return false }
        let nt = Tok(src: new, start: 0, len: new.count)
        // "Replace the first instance of either token with the new token and remove all other instances."
        if let j = set.firstIndex(where: { Self.same($0, new) }), j != i {
            if j < i { set.remove(at: i) } else { set[i] = nt; set.remove(at: j) }
        } else { set[i] = nt }
        update(set)
        return true
    }

    // MARK: supports

    /// Supported tokens per (element, attribute), lowercase; nil when the attribute defines none.
    static func supportedTokens(element: String, attribute: String) -> [String]? {
        switch (element, attribute) {
        case ("a", "rel"), ("area", "rel"), ("form", "rel"): return ["noopener", "noreferrer", "opener"]
        case ("link", "rel"): return ["dns-prefetch", "modulepreload", "preconnect", "prefetch", "preload", "stylesheet"]
        case ("iframe", "sandbox"):
            return ["allow-downloads", "allow-forms", "allow-modals", "allow-orientation-lock", "allow-pointer-lock",
                    "allow-popups", "allow-popups-to-escape-sandbox", "allow-presentation", "allow-same-origin",
                    "allow-scripts", "allow-top-navigation", "allow-top-navigation-by-user-activation",
                    "allow-top-navigation-to-custom-protocols"]
        default: return nil
        }
    }

    /// `supports(token)`: ASCII-case-insensitive membership in the supported set; TypeError when the
    /// attribute defines no supported tokens.
    func supports(_ token: JustDOMStr, element: String, attribute: String) throws -> Bool {
        guard let set = Self.supportedTokens(element: element, attribute: attribute) else {
            throw JustTokenListError(kind: .type, message: "DOMTokenList has no supported tokens.")
        }
        let t = token.toString().lowercased()
        return set.contains(t)
    }

    // MARK: String conveniences (tests and host glue)

    private func strs(_ a: [String]) -> [JustDOMStr] { a.map { arena.string($0) } }
    func add(_ a: String...) throws { let s = strs(a); defer { s.forEach { $0.release() } }; try add(s) }
    func remove(_ a: String...) throws { let s = strs(a); defer { s.forEach { $0.release() } }; try remove(s) }
    func contains(_ a: String) -> Bool { let s = arena.string(a); defer { s.release() }; return contains(s) }
    @discardableResult
    func toggle(_ a: String, force: Bool? = nil) throws -> Bool { let s = arena.string(a); defer { s.release() }; return try toggle(s, force: force) }
    @discardableResult
    func replace(_ a: String, with b: String) throws -> Bool {
        let x = arena.string(a), y = arena.string(b); defer { x.release(); y.release() }
        return try replace(x, with: y)
    }
    func itemString(_ i: Int) -> String? { guard let s: JustDOMStr = item(i) else { return nil }; defer { s.release() }; return s.toString() }
    var valueString: String { let s = value; defer { s.release() }; return s.toString() }
    func setValue(_ a: String) { let s = arena.string(a); defer { s.release() }; setValue(s) }
    func supports(_ a: String, element: String, attribute: String) throws -> Bool {
        let s = arena.string(a); defer { s.release() }
        return try supports(s, element: element, attribute: attribute)
    }
}

// MARK: - Hyperlink URL glue (HTMLHyperlinkElementUtils)

/// The URL record behind `<a>`/`<area>` (`href`, `origin`, `protocol`, `username`, `password`, `host`,
/// `hostname`, `port`, `pathname`, `search`, `hash`), over the WHATWG parser (`WHATWGURL`, D98). A value type:
/// the binding layer parses the `href` attribute against the document base URL on demand (and may cache it
/// next to the attribute string), reads parts, and for a setter writes `href` back as the new attribute.
nonisolated struct JustHyperlinkURL {
    enum Part: CaseIterable {
        case origin, `protocol`, username, password, host, hostname, port, pathname, search, hash
    }

    private(set) var url: WHATWGURL

    /// "parse the URL": `raw` against `base` (nil = no base). nil when it fails (getters then yield the raw
    /// attribute / "" per spec; the caller decides).
    init?(_ raw: String, base: WHATWGURL?) {
        guard let u = WHATWGURL.parse(raw, base: base) else { return nil }
        url = u
    }
    init(_ url: WHATWGURL) { self.url = url }

    var href: String { url.href }

    func get(_ part: Part) -> String {
        switch part {
        case .origin: return url.origin
        case .protocol: return url.protocolGetter
        case .username: return url.username
        case .password: return url.password
        case .host: return url.hostGetter
        case .hostname: return url.hostnameGetter
        case .port: return url.portGetter
        case .pathname: return url.pathname
        case .search: return url.search
        case .hash: return url.hash
        }
    }

    /// Applies a component setter. True when the URL changed (the caller then stores `href` as the attribute).
    /// `origin` is read-only. Setters that the spec's early-outs refuse leave the URL unchanged (false).
    mutating func set(_ part: Part, _ value: String) -> Bool {
        let before = url
        switch part {
        case .origin: return false
        case .protocol: url.setProtocol(value)
        case .username: url.setUsername(value)
        case .password: url.setPassword(value)
        case .host: url.setHost(value)
        case .hostname: url.setHostname(value)
        case .port: url.setPort(value)
        case .pathname: url.setPathname(value)
        case .search: url.setSearch(value)
        case .hash: url.setHash(value)
        }
        return url != before
    }

    /// Elements whose `href` IDL attribute reflects as a URL (by lowercase local name).
    static func resolvesHref(tag: String) -> Bool {
        tag == "a" || tag == "area" || tag == "link" || tag == "base"
    }

    /// `referrerPolicy`: limited to the referrer-policy tokens (ASCII case-insensitive); anything else reads "".
    static func referrerPolicy(_ raw: String?) -> String {
        guard let v = raw?.lowercased() else { return "" }
        switch v {
        case "no-referrer", "no-referrer-when-downgrade", "same-origin", "origin", "strict-origin",
             "origin-when-cross-origin", "strict-origin-when-cross-origin", "unsafe-url": return v
        default: return ""
        }
    }
}
