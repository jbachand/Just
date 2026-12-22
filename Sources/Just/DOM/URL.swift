// DOM/URL.swift — BRG-05b: the impl side of `interface URL` and `interface URLSearchParams`
// (Tools/just-idl/Overlay/url.idl -> Bindings/Web.generated.swift) over the BRG-05a parser (Net/WHATWGURL.swift).
// Binding logic ported from JeffJS StdLib 913–1570 (behaviour only).
//
// Web-API error texts come from JeffJS (StdLib 913–1570), not from Safari:
//   * `new URL(bad)`        TypeError "Failed to construct 'URL': Invalid URL" (with or without a base)
//   * URLSearchParams forEach without a callable: "URLSearchParams.forEach: callback is not a function"
//     (Bindings/RuntimeIter.swift, generic per interface)
// Where JeffJS has no text (it ignores a bad href, has no pair-length or Blob check) the binding runtime's generic
// "Type error" is used: `url.href = bad`, an init pair whose length is not 2, createObjectURL(non-Blob).
// Member order is WebKit's (Tools/just-idl/Overlay/url.idl header).
//
// Records (malloc'd, owned by the wrapper's class finalize):
//   URL             -> JustURLRecord             { url, params }  params = the URLSearchParams wrapper, BORROWED: the
//                                                                   [SameObject] cache slot of the URL owns it.
//   URLSearchParams -> JustURLSearchParamsRecord { list, owner }  owner = the URL wrapper, WEAK (a raw pointer, cleared
//                                                                   by the URL's finalize). No refcount cycle: a URL
//                                                                   whose searchParams was touched dies by refcount.
// The URL's searchParams is made on first access from the current query (equivalent to the spec's eager object: every
// later query change updates it).

import Foundation

// MARK: - Records

nonisolated struct JustURLRecord {
    var url: WHATWGURL
    var params: UnsafeMutablePointer<JustObject>?     // borrowed (see the file header)
}

nonisolated struct JustURLSearchParamsRecord {
    var list: [(name: String, value: String)]
    var owner: UnsafeMutablePointer<JustObject>?      // weak: the URL object whose query this list mirrors
}

@inline(__always) nonisolated func justURLRecord(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustURLRecord> {
    justIDLPayload(o).unsafelyUnwrapped.assumingMemoryBound(to: JustURLRecord.self)
}
@inline(__always) nonisolated func justURLSearchParamsRecord(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustURLSearchParamsRecord> {
    justIDLPayload(o).unsafelyUnwrapped.assumingMemoryBound(to: JustURLSearchParamsRecord.self)
}

nonisolated let justURLFinalize: JustFinalizeFn = { _, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    let r = p.assumingMemoryBound(to: JustURLRecord.self)
    // The params object is still allocated here (its free is parked behind ours, or it is dying with us).
    if let sp = r.pointee.params, !justCycleDying(sp), let sr = justHostPayload(sp) {
        sr.assumingMemoryBound(to: JustURLSearchParamsRecord.self).pointee.owner = nil
    }
    r.deinitialize(count: 1); r.deallocate()
    o.pointee.a = 0
}

nonisolated let justURLSearchParamsFinalize: JustFinalizeFn = { _, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    let r = p.assumingMemoryBound(to: JustURLSearchParamsRecord.self)
    if let u = r.pointee.owner, !justCycleDying(u), let ur = justHostPayload(u) {
        ur.assumingMemoryBound(to: JustURLRecord.self).pointee.params = nil
    }
    r.deinitialize(count: 1); r.deallocate()
    o.pointee.a = 0
}

// MARK: - Wrappers

/// A new URL wrapper (owned) for `url`, or .exception. nil: the realm has no URL interface.
nonisolated func justNewURLValue(_ h: JustHeapPtr, _ url: WHATWGURL, newTarget: JustValue = .undefined) -> JustValue? {
    guard let id = justIDLInterfaceId(h, "URL") else { return nil }
    let cls = justIDLWrapperClass(h, id, finalize: justURLFinalize)
    let r = UnsafeMutablePointer<JustURLRecord>.allocate(capacity: 1)
    r.initialize(to: JustURLRecord(url: url, params: nil))
    let v = justIDLNewWrapper(h, id, payload: UnsafeMutableRawPointer(r), cls: cls, newTarget: newTarget)
    if v.isException { r.deinitialize(count: 1); r.deallocate() }
    return v
}

/// A new URLSearchParams wrapper (owned), or .exception / nil like `justNewURLValue`.
nonisolated func justNewURLSearchParamsValue(_ h: JustHeapPtr, _ list: [(name: String, value: String)],
                                             owner: UnsafeMutablePointer<JustObject>?, newTarget: JustValue = .undefined) -> JustValue? {
    guard let id = justIDLInterfaceId(h, "URLSearchParams") else { return nil }
    let cls = justIDLWrapperClass(h, id, finalize: justURLSearchParamsFinalize)
    let r = UnsafeMutablePointer<JustURLSearchParamsRecord>.allocate(capacity: 1)
    r.initialize(to: JustURLSearchParamsRecord(list: list, owner: owner))
    let v = justIDLNewWrapper(h, id, payload: UnsafeMutableRawPointer(r), cls: cls, newTarget: newTarget)
    if v.isException { r.deinitialize(count: 1); r.deallocate() }
    return v
}

/// The `WHATWGURL` of a URL wrapper, nil when `v` is not one (fetch, WebSocket, Request take URL objects via ToString,
/// but host code can read the record directly).
nonisolated func justURLOf(_ h: JustHeapPtr, _ v: JustValue) -> WHATWGURL? {
    guard v.isObj, let id = justIDLInterfaceId(h, "URL"), justIDLImplements(h, v, id) else { return nil }
    return justURLRecord(v.objPtr).pointee.url
}

// MARK: - Helpers

@inline(__always) nonisolated private func str(_ h: JustHeapPtr, _ v: JustValue) -> String { justToSwiftString(h, v) ?? "" }
@inline(__always) nonisolated private func js(_ h: JustHeapPtr, _ s: String) -> JustValue { justNewString(h, s) }

/// application/x-www-form-urlencoded parse of a Swift string (UTF-8 bytes).
nonisolated private func justFormParse(_ s: Substring) -> [(name: String, value: String)] {
    WHATWGURL.formURLEncodedParse(Array(s.utf8)).map { (name: $0.0, value: $0.1) }
}
nonisolated private func justFormSerialize(_ l: [(name: String, value: String)]) -> String {
    WHATWGURL.formURLEncodedSerialize(l.map { ($0.name, $0.value) })
}

/// URLSearchParams "update" steps: the owner URL's query becomes the serialized list (null when empty).
nonisolated private func justURLSearchParamsUpdate(_ r: UnsafeMutablePointer<JustURLSearchParamsRecord>) {
    guard let u = r.pointee.owner else { return }
    let ur = justURLRecord(u)
    let s = justFormSerialize(r.pointee.list)
    ur.pointee.url.query = s.isEmpty ? nil : s
    if s.isEmpty { ur.pointee.url.stripTrailingSpacesFromOpaquePath() }
}

/// After the URL's query changed: its URLSearchParams (if made) re-reads it.
nonisolated private func justURLQueryChanged(_ r: UnsafeMutablePointer<JustURLRecord>) {
    guard let sp = r.pointee.params else { return }
    justURLSearchParamsRecord(sp).pointee.list = justFormParse(Substring(r.pointee.url.query ?? ""))
}

// MARK: - URL (generated impl contract)

nonisolated func justImpl_URL_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ url: JustValue, _ base: JustValue) -> JustValue {
    let input = str(h, url)
    var parsed: WHATWGURL?
    if base.isUndefined {
        parsed = WHATWGURL.parse(input, base: nil as WHATWGURL?)
    } else if let b = WHATWGURL.parse(str(h, base), base: nil as WHATWGURL?) {
        parsed = WHATWGURL.parse(input, base: b)
    }
    guard let u = parsed else {
        return justThrow(h, .typeError, "Failed to construct 'URL': Invalid URL")     // JeffJS StdLib urlConstructor
    }
    return justNewURLValue(h, u, newTarget: newTarget) ?? justThrow(h, .typeError, "Illegal constructor")
}

/// URL.parse / URL.canParse: the "API URL parser" (a failing base fails the whole parse).
nonisolated private func justURLAPIParse(_ h: JustHeapPtr, _ url: JustValue, _ base: JustValue) -> WHATWGURL? {
    if base.isUndefined { return WHATWGURL.parse(str(h, url), base: nil as WHATWGURL?) }
    guard let b = WHATWGURL.parse(str(h, base), base: nil as WHATWGURL?) else { return nil }
    return WHATWGURL.parse(str(h, url), base: b)
}

nonisolated func justImpl_URL_static_parse(_ h: JustHeapPtr, _ url: JustValue, _ base: JustValue) -> JustValue {
    guard let u = justURLAPIParse(h, url, base) else { return .null }
    return justNewURLValue(h, u) ?? .null
}
nonisolated func justImpl_URL_static_canParse(_ h: JustHeapPtr, _ url: JustValue, _ base: JustValue) -> Bool {
    justURLAPIParse(h, url, base) != nil
}

nonisolated func justImpl_URL_toJSON(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    js(h, justURLRecord(o).pointee.url.href)
}

nonisolated func justImpl_URL_get_href(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    js(h, justURLRecord(o).pointee.url.href)
}
nonisolated func justImpl_URL_set_href(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    let r = justURLRecord(o)
    guard r.pointee.url.setHref(str(h, v)) else { _ = justThrow(h, .typeError, "Type error"); return }
    justURLQueryChanged(r)
}
nonisolated func justImpl_URL_get_origin(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    // A file: URL's origin reads "file://" (JeffJS urlPopulate; WebKit agrees).
    let u = justURLRecord(o).pointee.url
    return js(h, u.scheme == "file" ? "file://" : u.origin)
}
nonisolated func justImpl_URL_get_protocol(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    js(h, justURLRecord(o).pointee.url.protocolGetter)
}
nonisolated func justImpl_URL_set_protocol(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justURLRecord(o).pointee.url.setProtocol(str(h, v))
}
nonisolated func justImpl_URL_get_username(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    js(h, justURLRecord(o).pointee.url.username)
}
nonisolated func justImpl_URL_set_username(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justURLRecord(o).pointee.url.setUsername(str(h, v))
}
nonisolated func justImpl_URL_get_password(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    js(h, justURLRecord(o).pointee.url.password)
}
nonisolated func justImpl_URL_set_password(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justURLRecord(o).pointee.url.setPassword(str(h, v))
}
nonisolated func justImpl_URL_get_host(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    js(h, justURLRecord(o).pointee.url.hostGetter)
}
nonisolated func justImpl_URL_set_host(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justURLRecord(o).pointee.url.setHost(str(h, v))
}
nonisolated func justImpl_URL_get_hostname(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    js(h, justURLRecord(o).pointee.url.hostnameGetter)
}
nonisolated func justImpl_URL_set_hostname(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justURLRecord(o).pointee.url.setHostname(str(h, v))
}
nonisolated func justImpl_URL_get_port(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    js(h, justURLRecord(o).pointee.url.portGetter)
}
nonisolated func justImpl_URL_set_port(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justURLRecord(o).pointee.url.setPort(str(h, v))
}
nonisolated func justImpl_URL_get_pathname(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    js(h, justURLRecord(o).pointee.url.pathname)
}
nonisolated func justImpl_URL_set_pathname(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justURLRecord(o).pointee.url.setPathname(str(h, v))
}
nonisolated func justImpl_URL_get_hash(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    js(h, justURLRecord(o).pointee.url.hash)
}
nonisolated func justImpl_URL_set_hash(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justURLRecord(o).pointee.url.setHash(str(h, v))
}
nonisolated func justImpl_URL_get_search(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    js(h, justURLRecord(o).pointee.url.search)
}
nonisolated func justImpl_URL_set_search(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    let r = justURLRecord(o)
    r.pointee.url.setSearch(str(h, v))
    justURLQueryChanged(r)
}
/// Called once per URL (the generated thunk caches the result in the [SameObject] slot, which owns it).
nonisolated func justImpl_URL_get_searchParams(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let r = justURLRecord(o)
    guard let v = justNewURLSearchParamsValue(h, justFormParse(Substring(r.pointee.url.query ?? "")), owner: o) else {
        return justThrow(h, .typeError, "Illegal constructor")
    }
    if v.isObj { r.pointee.params = v.objPtr }
    return v
}

// MARK: - URL.createObjectURL / revokeObjectURL (File API §8.3) — host hook

/// A Blob's contents, handed to the host's blob URL store.
nonisolated public struct JustBlobContents: Sendable {
    public var bytes: [UInt8]
    public var type: String
    public init(bytes: [UInt8], type: String) { self.bytes = bytes; self.type = type }
}

/// The embedder's blob URL store (the app's BlobURLStore): `createObjectURL` returns the `blob:<origin>/<uuid>` URL
/// it registered (nil = refuse: the call throws "Type error"); `revokeObjectURL` gets every string passed to
/// `URL.revokeObjectURL` (the store ignores URLs it does not know, as the spec says). Set per realm with
/// `JustContext.blobURLHost`. Runtime thread only.
nonisolated public protocol JustBlobURLHost: AnyObject {
    func createObjectURL(_ blob: JustBlobContents) -> String?
    func revokeObjectURL(_ url: String)
    /// BRG-10b: the contents behind a `blob:` URL for fetch (nil = unknown / revoked). Default: nil (DOM/Fetch.swift).
    func resolveObjectURL(_ url: String) -> JustBlobContents?
}

/// The contents of `v` if it is a Blob (or File) wrapper (BRG-09's payload, DOM/FetchBlob.swift).
nonisolated func justBlobContentsOf(_ h: JustHeapPtr, _ v: JustValue) -> JustBlobContents? {
    guard let d = justBlobDataIfBlob(h, v) else { return nil }
    return JustBlobContents(bytes: d.bytes, type: d.type)
}

nonisolated func justImpl_URL_static_createObjectURL(_ h: JustHeapPtr, _ blob: JustValue) -> JustValue {
    guard let data = justBlobContentsOf(h, blob),
          let host = justHostStateIfAny(h.pointee.realm)?.blobURLHost,
          let url = host.createObjectURL(data) else {
        return justThrow(h, .typeError, "Type error")
    }
    return js(h, url)
}
nonisolated func justImpl_URL_static_revokeObjectURL(_ h: JustHeapPtr, _ url: JustValue) {
    justHostStateIfAny(h.pointee.realm)?.blobURLHost?.revokeObjectURL(str(h, url))
}

// MARK: - URLSearchParams (generated impl contract)

nonisolated func justImpl_URLSearchParams_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ initValue: JustIDLUnion) -> JustValue {
    var list: [(name: String, value: String)] = []
    switch initValue.tag {
    case 0:     // sequence<sequence<USVString>>: each element an array of strings
        let l = initValue.list
        for i in 0..<l.count {
            let pair = l.ptr.unsafelyUnwrapped[i]
            // The generated conversion made each element a fresh Array of strings.
            guard pair.isObj, justArrLength(h, pair.objPtr) == 2 else { return justThrow(h, .typeError, "Type error") }
            let n = justGetIndex(h, pair.objPtr, 0), v = justGetIndex(h, pair.objPtr, 1)
            list.append((str(h, n), str(h, v)))
            justFree(h, n); justFree(h, v)
        }
    case 1:     // record<USVString, USVString>: flat key, value pairs
        let l = initValue.list
        var i = 0, at: [String: Int] = [:]
        while i + 1 < l.count {
            // Keys become USVStrings here, so two keys can collide ('\uD835x', '\uD83Dx'): the later value replaces
            // the earlier one in place (WebIDL record conversion; WPT urlsearchparams-constructor).
            let k = str(h, l.ptr.unsafelyUnwrapped[i]), v = str(h, l.ptr.unsafelyUnwrapped[i + 1])
            if let j = at[k] { list[j].value = v } else { at[k] = list.count; list.append((k, v)) }
            i += 2
        }
    case 2:     // USVString: a leading "?" is dropped
        var s = Substring(str(h, initValue.value))
        if s.first == "?" { s = s.dropFirst() }
        list = justFormParse(s)
    default:    // undefined (the default "")
        break
    }
    return justNewURLSearchParamsValue(h, list, owner: nil, newTarget: newTarget) ?? justThrow(h, .typeError, "Illegal constructor")
}

nonisolated func justImpl_URLSearchParams_get_size(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    UInt32(clamping: justURLSearchParamsRecord(o).pointee.list.count)
}

nonisolated func justImpl_URLSearchParams_append(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue, _ value: JustValue) {
    let r = justURLSearchParamsRecord(o)
    r.pointee.list.append((str(h, name), str(h, value)))
    justURLSearchParamsUpdate(r)
}

nonisolated func justImpl_URLSearchParams_delete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue, _ value: JustValue) {
    let r = justURLSearchParamsRecord(o)
    let n = str(h, name)
    if value.isUndefined { r.pointee.list.removeAll { $0.name == n } }
    else { let v = str(h, value); r.pointee.list.removeAll { $0.name == n && $0.value == v } }
    justURLSearchParamsUpdate(r)
}

nonisolated func justImpl_URLSearchParams_get(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue) -> JustValue {
    let n = str(h, name)
    guard let p = justURLSearchParamsRecord(o).pointee.list.first(where: { $0.name == n }) else { return .null }
    return js(h, p.value)
}

nonisolated func justImpl_URLSearchParams_getAll(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue) -> JustValue {
    let n = str(h, name)
    let vals = justURLSearchParamsRecord(o).pointee.list.filter { $0.name == n }.map { js(h, $0.value) }
    if vals.isEmpty { return justNewArray(h, capacity: 0) }
    return vals.withUnsafeBufferPointer { justNewArrayFrom(h, $0.baseAddress!, $0.count, consume: true) }
}

nonisolated func justImpl_URLSearchParams_has(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue, _ value: JustValue) -> Bool {
    let n = str(h, name), l = justURLSearchParamsRecord(o).pointee.list
    if value.isUndefined { return l.contains { $0.name == n } }
    let v = str(h, value)
    return l.contains { $0.name == n && $0.value == v }
}

nonisolated func justImpl_URLSearchParams_set(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ name: JustValue, _ value: JustValue) {
    let r = justURLSearchParamsRecord(o)
    let n = str(h, name), v = str(h, value)
    if let first = r.pointee.list.firstIndex(where: { $0.name == n }) {
        r.pointee.list[first].value = v
        var i = r.pointee.list.count - 1
        while i > first { if r.pointee.list[i].name == n { r.pointee.list.remove(at: i) }; i -= 1 }
    } else {
        r.pointee.list.append((n, v))
    }
    justURLSearchParamsUpdate(r)
}

/// Stable sort by name, comparing UTF-16 code units (so U+FFFD sorts after an astral character's surrogates).
nonisolated func justImpl_URLSearchParams_sort(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    let r = justURLSearchParamsRecord(o)
    let l = r.pointee.list
    let keys = l.map { Array($0.name.utf16) }
    let order = l.indices.sorted { a, b in
        if keys[a] == keys[b] { return a < b }
        return keys[a].lexicographicallyPrecedes(keys[b])
    }
    r.pointee.list = order.map { l[$0] }
    justURLSearchParamsUpdate(r)
}

nonisolated func justImpl_URLSearchParams_toString(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    js(h, justFormSerialize(justURLSearchParamsRecord(o).pointee.list))
}

/// Pair `i` of the list (owned key / value strings): 1, or 0 past the end.
nonisolated func justImpl_URLSearchParams_pairAt(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32,
                                                 _ k: UnsafeMutablePointer<UInt64>, _ v: UnsafeMutablePointer<UInt64>) -> Int32 {
    let l = justURLSearchParamsRecord(o).pointee.list
    guard Int(i) < l.count else { return 0 }
    k.pointee = js(h, l[Int(i)].name).bits
    v.pointee = js(h, l[Int(i)].value).bits
    return 1
}
