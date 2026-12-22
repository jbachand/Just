// DOM/FetchTypes.swift — BRG-09: shared plumbing of the fetch value types (Tools/just-idl/Overlay/fetchtypes.idl ->
// Bindings/Web.generated.swift) and the `Headers` interface.
//
// Files: FetchTypes.swift (records, byte/string helpers, promises, Headers), FetchBlob.swift (Blob, File, FormData,
// multipart / urlencoded codecs), FetchBody.swift (the Body mixin, Request, Response).
//
// Model (D96: wrappers own their payload): every wrapper's payload word is a retained Swift object.
//   * `JustFetchHeaders` = a header list + guard. A Request / Response holds one; its `headers` getter ([SameObject])
//     makes ONE Headers wrapper over the same object, so `r.headers.set(..)` is seen by the request.
//   * `JustBlobData` = bytes + type (+ name / lastModified for a File). Immutable; slices copy.
//   * `JustFormDataList` = entries whose value is a string or an owned File wrapper (traced).
//   * `JustFetchRequest` / `JustFetchResponse` (FetchBody.swift).
// Texts: JeffJS / app polyfill wording where it exists ("Invalid header name: 'x'", "Header pair must have exactly two
// items"); see FetchBody.swift's header for the rule.
// Header rules (forbidden names, safelists) come from Net/CORS.swift (`JustCORS`, BRG-10a).

import Foundation

// MARK: - Realm base URL (relative Request / Response.redirect URLs)

nonisolated extension JustContext {
    /// BRG-09: the URL relative `Request` / `Response.redirect` URLs resolve against (the document's base URL; the
    /// host sets it when it loads a page). nil = none: a relative URL is then invalid.
    public var baseURL: String? {
        get { justHostStateIfAny(realm)?.fetchBaseURL }
        set { live(); justHostState(realm).fetchBaseURL = newValue }
    }
}

@inline(__always) nonisolated func justFetchBaseURL(_ h: JustHeapPtr) -> String? {
    justHostStateIfAny(h.pointee.realm)?.fetchBaseURL
}

/// Parses `s` against the realm's base URL.
nonisolated func justFetchParseURL(_ h: JustHeapPtr, _ s: String) -> WHATWGURL? {
    WHATWGURL.parse(s, base: justFetchBaseURL(h))
}

// MARK: - Payload boxes

/// Retains `o` as a wrapper payload.
@inline(__always) nonisolated func justFetchRetain(_ o: AnyObject) -> UnsafeMutableRawPointer {
    Unmanaged.passRetained(o).toOpaque()
}
/// The payload object of wrapper `o` (unretained).
@inline(__always) nonisolated func justFetchPayload<T: AnyObject>(_ o: UnsafeMutablePointer<JustObject>, _: T.Type) -> T {
    Unmanaged<T>.fromOpaque(justIDLPayload(o).unsafelyUnwrapped).takeUnretainedValue()
}

/// Finalizer of every wrapper whose payload is a plain retained Swift object (no JS values inside).
nonisolated let justFetchReleaseFinalize: JustFinalizeFn = { _, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    Unmanaged<AnyObject>.fromOpaque(p).release()
    o.pointee.a = 0
}

/// The interface id of `name` in the current realm's table (the impls are called only through it, so it exists).
@inline(__always) nonisolated func justFetchId(_ h: JustHeapPtr, _ name: StaticString) -> Int {
    justIDLInterfaceId(h, name) ?? -1
}

/// A new wrapper of interface `name` over `box` (retained here). `newTarget` from a constructor (subclassing).
nonisolated func justFetchNewWrapper(_ h: JustHeapPtr, _ name: StaticString, _ box: AnyObject, newTarget: JustValue = .undefined,
                                     finalize: JustFinalizeFn = justFetchReleaseFinalize, trace: JustTraceFn? = nil) -> JustValue {
    let id = justFetchId(h, name)
    let cls = justIDLWrapperClass(h, id, finalize: finalize, trace: trace)
    let p = justFetchRetain(box)
    let v = justIDLNewWrapper(h, id, payload: p, cls: cls, newTarget: newTarget)
    if v.isException { Unmanaged<AnyObject>.fromOpaque(p).release() }
    return v
}

// MARK: - Strings and bytes

/// The code units of a byte string (every unit <= 0xFF) as bytes.
nonisolated func justFetchByteString(_ h: JustHeapPtr, _ v: JustValue) -> [UInt8] {
    guard v.isString else { return [] }
    let u = justStringUnits(h, v)
    if let l = u.latin1 { return Array(UnsafeBufferPointer(start: l, count: u.count)) }
    var out = [UInt8](repeating: 0, count: u.count)
    for i in 0..<u.count { out[i] = UInt8(truncatingIfNeeded: u[i]) }
    return out
}
/// A JS string of the bytes as code units (a ByteString result). Owned.
nonisolated func justFetchNewByteString(_ h: JustHeapPtr, _ b: [UInt8]) -> JustValue {
    if b.isEmpty { return justNewString(h, "") }
    return b.withUnsafeBufferPointer { justNewStringLatin1(h, $0.baseAddress!, $0.count) }
}
/// A JS string from a Swift string. Owned.
@inline(__always) nonisolated func justFetchNewString(_ h: JustHeapPtr, _ s: String) -> JustValue { justNewString(h, s) }

/// A converted (USV/DOM) string as Swift.
@inline(__always) nonisolated func justFetchSwift(_ h: JustHeapPtr, _ v: JustValue) -> String { justToSwiftString(h, v) ?? "" }

/// UTF-8 decode (WHATWG "UTF-8 decode": a leading BOM is skipped, malformed input becomes U+FFFD).
nonisolated func justFetchUTF8Decode(_ b: [UInt8]) -> String {
    if b.count >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF { return String(decoding: b[3...], as: UTF8.self) }
    return String(decoding: b, as: UTF8.self)
}

@inline(__always) nonisolated func justFetchLower(_ c: UInt8) -> UInt8 { c >= 0x41 && c <= 0x5A ? c + 32 : c }
nonisolated func justFetchLower(_ b: [UInt8]) -> [UInt8] { b.map(justFetchLower) }
nonisolated func justFetchLatin1String(_ b: [UInt8]) -> String { String(b.map { Character(Unicode.Scalar($0)) }) }

/// HTTP whitespace (Fetch): TAB, LF, CR, SP.
@inline(__always) nonisolated func justFetchIsHTTPWhitespace(_ c: UInt8) -> Bool { c == 0x09 || c == 0x0A || c == 0x0D || c == 0x20 }

nonisolated func justFetchTrimHTTP(_ b: [UInt8]) -> [UInt8] {
    var lo = 0, hi = b.count
    while lo < hi && justFetchIsHTTPWhitespace(b[lo]) { lo += 1 }
    while hi > lo && justFetchIsHTTPWhitespace(b[hi - 1]) { hi -= 1 }
    return Array(b[lo..<hi])
}

/// RFC 9110 token character.
@inline(__always) nonisolated func justFetchIsTokenChar(_ c: UInt8) -> Bool {
    switch c {
    case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return true
    case 0x21, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2A, 0x2B, 0x2D, 0x2E, 0x5E, 0x5F, 0x60, 0x7C, 0x7E: return true
    default: return false
    }
}
nonisolated func justFetchIsToken(_ b: [UInt8]) -> Bool { !b.isEmpty && b.allSatisfy(justFetchIsTokenChar) }

/// The Blob / File `type` rule: ASCII-lowercased, or "" when any code unit is outside U+0020...U+007E.
nonisolated func justFetchBlobType(_ s: String) -> String {
    for u in s.utf16 where u < 0x20 || u > 0x7E { return "" }
    return s.lowercased()
}

// MARK: - Promises

/// A promise fulfilled with `v` (consumed); `.exception` passes through (the generated thunk turns it into a rejection).
nonisolated func justFetchResolved(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    if v.isException { return v }
    let p = justNewPromiseValue(h)
    justPromiseSettleAndTrigger(h, p.objPtr, rejected: false, value: v)
    return p
}

/// A new ArrayBuffer holding `b`. Owned or .exception.
nonisolated func justFetchNewArrayBuffer(_ h: JustHeapPtr, _ b: [UInt8]) -> JustValue {
    let v = justNewArrayBuffer(h, byteLength: b.count)
    if v.isException || b.isEmpty { return v }
    if let dst = justBufferBytes(v.objPtr) { b.withUnsafeBytes { dst.copyMemory(from: $0) } }
    return v
}
/// A new Uint8Array holding `b`. Owned or .exception.
nonisolated func justFetchNewUint8Array(_ h: JustHeapPtr, _ b: [UInt8]) -> JustValue {
    let v = justNewTypedArray(h, kind: JustTAKind.uint8, length: b.count)
    if v.isException || b.isEmpty { return v }
    if let dst = justIDLBufferBytes(v) { b.withUnsafeBytes { dst.copyMemory(from: $0) } }
    return v
}
/// A JS array of owned values (consumed).
nonisolated func justFetchNewArray(_ h: JustHeapPtr, _ vals: [JustValue]) -> JustValue {
    if vals.isEmpty { return justNewArray(h, capacity: 0) }
    return vals.withUnsafeBufferPointer { justNewArrayFrom(h, $0.baseAddress!, $0.count, consume: true) }
}

// MARK: - Headers (Fetch §5.1)

nonisolated enum JustHeadersGuard { case none, request, requestNoCors, response, immutable }

/// A header list + guard. Names keep their first spelling; lookups are byte-case-insensitive.
nonisolated final class JustFetchHeaders {
    var list: [(name: [UInt8], value: [UInt8])] = []
    var guardKind: JustHeadersGuard = .none
    /// The sort-and-combine result, cached until the next change (pair iteration re-reads it per step).
    private var sortedCache: [(name: [UInt8], value: [UInt8])]? = nil

    init(guardKind: JustHeadersGuard = .none) { self.guardKind = guardKind }
    func copy(guardKind g: JustHeadersGuard? = nil) -> JustFetchHeaders {
        let c = JustFetchHeaders(guardKind: g ?? guardKind)
        c.list = list
        return c
    }
    private func changed() { sortedCache = nil }

    func contains(_ lname: [UInt8]) -> Bool { list.contains { justFetchLower($0.name) == lname } }
    /// "get": the values of `name` joined by ", ", nil when absent.
    func get(_ lname: [UInt8]) -> [UInt8]? {
        var out: [UInt8]? = nil
        for e in list where justFetchLower(e.name) == lname {
            if out == nil { out = e.value } else { out! += [0x2C, 0x20] + e.value }
        }
        return out
    }
    func getString(_ name: String) -> String? { get(Array(name.utf8)).map(justFetchLatin1String) }
    func append(_ name: [UInt8], _ value: [UInt8]) {
        let l = justFetchLower(name)
        let n = list.first { justFetchLower($0.name) == l }?.name ?? name
        list.append((n, value)); changed()
    }
    func remove(_ lname: [UInt8]) { list.removeAll { justFetchLower($0.name) == lname }; changed() }
    func set(_ name: [UInt8], _ value: [UInt8]) {
        let l = justFetchLower(name)
        if let i = list.firstIndex(where: { justFetchLower($0.name) == l }) {
            list[i].value = value
            var k = i + 1
            while k < list.count { if justFetchLower(list[k].name) == l { list.remove(at: k) } else { k += 1 } }
        } else {
            list.append((name, value))
        }
        changed()
    }
    /// "sort and combine": lowercase names in byte order; values combined except each `set-cookie` stays separate.
    func sortedAndCombined() -> [(name: [UInt8], value: [UInt8])] {
        if let c = sortedCache { return c }
        var names: [[UInt8]] = []
        for e in list { let l = justFetchLower(e.name); if !names.contains(l) { names.append(l) } }
        names.sort { $0.lexicographicallyPrecedes($1) }
        var out: [(name: [UInt8], value: [UInt8])] = []
        let sc = Array("set-cookie".utf8)
        for n in names {
            if n == sc { for e in list where justFetchLower(e.name) == sc { out.append((n, e.value)) } }
            else if let v = get(n) { out.append((n, v)) }
        }
        sortedCache = out
        return out
    }
}

/// Header-name / value validation (throws WebKit's texts). Returns the normalized value, nil after throwing.
nonisolated func justFetchCheckHeader(_ h: JustHeapPtr, _ name: [UInt8], _ value: [UInt8]) -> [UInt8]? {
    if !justFetchIsToken(name) {
        _ = justThrow(h, .typeError, "Invalid header name: '\(justFetchLatin1String(name))'")
        return nil
    }
    let v = justFetchTrimHTTP(value)
    if v.contains(where: { $0 == 0 || $0 == 0x0A || $0 == 0x0D }) {
        _ = justThrow(h, .typeError, "Header '\(justFetchLatin1String(name))' has invalid value: '\(justFetchLatin1String(v))'")
        return nil
    }
    return v
}
@discardableResult
nonisolated func justFetchCheckName(_ h: JustHeapPtr, _ name: [UInt8]) -> Bool {
    if justFetchIsToken(name) { return true }
    _ = justThrow(h, .typeError, "Invalid header name: '\(justFetchLatin1String(name))'")
    return false
}

/// Fetch "forbidden request-header" (name, value): the JustCORS name set plus the method-override headers whose
/// value names a forbidden method.
nonisolated func justFetchIsForbiddenRequestHeader(_ lname: [UInt8], _ value: [UInt8]) -> Bool {
    let n = justFetchLatin1String(lname)
    if JustCORS.isForbiddenRequestHeader(n) { return true }
    if n == "x-http-method" || n == "x-http-method-override" || n == "x-method-override" {
        for part in value.split(separator: 0x2C) {
            let m = justFetchLatin1String(justFetchTrimHTTP(Array(part))).uppercased()
            if JustCORS.forbiddenMethods.contains(m) { return true }
        }
    }
    return false
}

/// Fetch "CORS-unsafe request-header byte".
@inline(__always) nonisolated func justFetchIsCORSUnsafeByte(_ c: UInt8) -> Bool {
    (c < 0x20 && c != 0x09) || c == 0x22 || c == 0x28 || c == 0x29 || c == 0x3A || c == 0x3C || c == 0x3E || c == 0x3F
        || c == 0x40 || c == 0x5B || c == 0x5C || c == 0x5D || c == 0x7B || c == 0x7D || c == 0x7F
}

/// Fetch "no-CORS-safelisted request-header" (name, value).
nonisolated func justFetchIsNoCorsSafelisted(_ lname: [UInt8], _ value: [UInt8]) -> Bool {
    let n = justFetchLatin1String(lname)
    guard ["accept", "accept-language", "content-language", "content-type"].contains(n) else { return false }
    if value.count > 128 { return false }
    switch n {
    case "accept":
        return !value.contains(where: justFetchIsCORSUnsafeByte)
    case "accept-language", "content-language":
        return value.allSatisfy { c in
            (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
                || c == 0x20 || c == 0x2A || c == 0x2C || c == 0x2D || c == 0x2E || c == 0x3B || c == 0x3D
        }
    default:
        if value.contains(where: justFetchIsCORSUnsafeByte) { return false }
        return JustCORS.simpleContentTypes.contains(JustCORS.mimeType(fromContentType: justFetchLatin1String(value)))
    }
}

/// Headers.append's steps after validation (shared by `fill`). false = threw.
nonisolated func justFetchHeadersAppend(_ h: JustHeapPtr, _ hd: JustFetchHeaders, _ name: [UInt8], _ rawValue: [UInt8]) -> Bool {
    guard let value = justFetchCheckHeader(h, name, rawValue) else { return false }
    let l = justFetchLower(name)
    switch hd.guardKind {
    case .immutable:
        _ = justThrow(h, .typeError, "Headers object's guard is 'immutable'"); return false
    case .request:
        if justFetchIsForbiddenRequestHeader(l, value) { return true }
    case .requestNoCors:
        var combined = hd.get(l) ?? []
        combined += combined.isEmpty ? value : [0x2C, 0x20] + value
        if !justFetchIsNoCorsSafelisted(l, combined) { return true }
    case .response:
        if JustCORS.forbiddenResponseHeaders.contains(justFetchLatin1String(l)) { return true }
    case .none: break
    }
    hd.append(name, value)
    return true
}

/// "fill" a Headers object from a converted HeadersInit union (tag 0 = sequence of pairs as JS arrays, 1 = record
/// key/value list, -1 = absent). false = threw.
nonisolated func justFetchHeadersFill(_ h: JustHeapPtr, _ hd: JustFetchHeaders, _ u: JustIDLUnion) -> Bool {
    guard u.tag >= 0, let p = u.list.ptr else { return true }
    if u.tag == 0 {
        for i in 0..<u.list.count {
            let pair = p[i]
            guard pair.isObj else { continue }
            let len = justGet(h, pair.objPtr, JA.length)
            let n = len.isNumber ? Int(len.number) : 0
            justFree(h, len)
            if n != 2 { _ = justThrow(h, .typeError, "Header pair must have exactly two items"); return false }
            let k = justGetIndex(h, pair.objPtr, 0), v = justGetIndex(h, pair.objPtr, 1)
            defer { justFree(h, k); justFree(h, v) }
            if !justFetchHeadersAppend(h, hd, justFetchByteString(h, k), justFetchByteString(h, v)) { return false }
        }
    } else {
        for i in Swift.stride(from: 0, to: u.list.count - 1, by: 2) {
            if !justFetchHeadersAppend(h, hd, justFetchByteString(h, p[i]), justFetchByteString(h, p[i + 1])) { return false }
        }
    }
    return true
}

/// The Headers wrapper of `hd` (owned, new).
nonisolated func justFetchNewHeadersWrapper(_ h: JustHeapPtr, _ hd: JustFetchHeaders) -> JustValue {
    justFetchNewWrapper(h, "Headers", hd)
}

@inline(__always) nonisolated func justFetchHeadersOf(_ o: UnsafeMutablePointer<JustObject>) -> JustFetchHeaders {
    justFetchPayload(o, JustFetchHeaders.self)
}

// MARK: Generated impl contract: Headers

nonisolated func justImpl_Headers_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ initU: JustIDLUnion) -> JustValue {
    let hd = JustFetchHeaders()
    if !justFetchHeadersFill(h, hd, initU) { return .exception }
    return justFetchNewWrapper(h, "Headers", hd, newTarget: newTarget)
}
nonisolated func justImpl_Headers_append(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue, _ value: JustValue) {
    _ = justFetchHeadersAppend(h, justFetchHeadersOf(o), justFetchByteString(h, name), justFetchByteString(h, value))
}
nonisolated func justImpl_Headers_delete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue) {
    let n = justFetchByteString(h, name)
    guard justFetchCheckName(h, n) else { return }
    let hd = justFetchHeadersOf(o), l = justFetchLower(n)
    switch hd.guardKind {
    case .immutable: _ = justThrow(h, .typeError, "Headers object's guard is 'immutable'"); return
    case .request: if justFetchIsForbiddenRequestHeader(l, []) { return }
    case .requestNoCors:
        if !["accept", "accept-language", "content-language", "content-type"].contains(justFetchLatin1String(l)) { return }
    case .response: if JustCORS.forbiddenResponseHeaders.contains(justFetchLatin1String(l)) { return }
    case .none: break
    }
    if hd.contains(l) { hd.remove(l) }
}
nonisolated func justImpl_Headers_get(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue) -> JustValue {
    let n = justFetchByteString(h, name)
    guard justFetchCheckName(h, n) else { return .exception }
    guard let v = justFetchHeadersOf(o).get(justFetchLower(n)) else { return .null }
    return justFetchNewByteString(h, v)
}
nonisolated func justImpl_Headers_getSetCookie(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let sc = Array("set-cookie".utf8)
    let vals = justFetchHeadersOf(o).list.filter { justFetchLower($0.name) == sc }.map { justFetchNewByteString(h, $0.value) }
    return justFetchNewArray(h, vals)
}
nonisolated func justImpl_Headers_has(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue) -> Bool {
    let n = justFetchByteString(h, name)
    guard justFetchCheckName(h, n) else { return false }
    return justFetchHeadersOf(o).contains(justFetchLower(n))
}
nonisolated func justImpl_Headers_set(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue, _ value: JustValue) {
    let n = justFetchByteString(h, name)
    guard let v = justFetchCheckHeader(h, n, justFetchByteString(h, value)) else { return }
    let hd = justFetchHeadersOf(o), l = justFetchLower(n)
    switch hd.guardKind {
    case .immutable: _ = justThrow(h, .typeError, "Headers object's guard is 'immutable'"); return
    case .request: if justFetchIsForbiddenRequestHeader(l, v) { return }
    case .requestNoCors: if !justFetchIsNoCorsSafelisted(l, v) { return }
    case .response: if JustCORS.forbiddenResponseHeaders.contains(justFetchLatin1String(l)) { return }
    case .none: break
    }
    hd.set(n, v)
}
nonisolated func justImpl_Headers_pairAt(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32,
                                         _ k: UnsafeMutablePointer<UInt64>, _ v: UnsafeMutablePointer<UInt64>) -> Int32 {
    let s = justFetchHeadersOf(o).sortedAndCombined()
    if Int(i) >= s.count { return 0 }
    k.pointee = justFetchNewByteString(h, s[Int(i)].name).bits
    v.pointee = justFetchNewByteString(h, s[Int(i)].value).bits
    return 1
}
