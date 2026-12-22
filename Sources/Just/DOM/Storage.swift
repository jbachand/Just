// DOM/Storage.swift — BRG-12b: Web Storage (HTML §12.2): the Storage interface (a legacy platform object with named
// properties), window.localStorage / window.sessionStorage, StorageEvent, and the storage-event broadcast.
//
// IDL: Tools/just-idl/Overlay/brg12b.idl -> Bindings/Web.generated.swift. The areas themselves are BRG-12a's pure
// store (Net/WebStorageStore.swift); key order is WebKit's hash-table order (Net/WebStorageOrder.swift).
// Behaviour (texts: JeffJS DOM/JeffJSStorageBridge.swift + the app's polyfills; key order: WTF HashMap, Golden/storage.order.txt):
//   * window.localStorage / sessionStorage: own accessors of the global, get only ("get localStorage", length 0),
//     {E, C}; a getter called on a non-window throws "The Window.localStorage getter can only be used on instances of
//     Window"; the same Storage object every time (per realm and kind).
//   * Storage: no constructor ("Illegal constructor"); named properties = the area's keys, visible unless shadowed by
//     the prototype chain (`localStorage.length` stays the getter, `getItem('length')` the item); a named property is
//     {value, W, E, C}; assigning / defineProperty with a data descriptor = setItem (ToString); delete = removeItem;
//     an accessor descriptor throws "Cannot set named properties on this object" (strict or not).
//   * setItem past the quota (5 MiB per origin: key + value bytes, 1 or 2 per code unit) throws a DOMException
//     QuotaExceededError "The quota has been exceeded." (code 22) and changes nothing.
//   * no StorageEvent for a setItem that stores the same value, a removeItem of an absent key, a clear of an empty area.
//   * an opaque origin (no origin configured) throws SecurityError "The operation is insecure." from the getter.
// Spec over WebKit (known): `Object.keys(localStorage)` lists only VISIBLE names (WebKit lists every key, even
// `length` / `getItem` that the prototype shadows). Lone surrogates in keys / values become U+FFFD (the store
// protocol is Swift `String`).
//
// Hosts: `JustWebStorageHost` (the persistent store per origin, the session store, the cross-runtime broadcast hook);
// `JustContext.configureWebStorage(origin:url:browsingContext:host:)` gives a realm its document origin. Storage
// events: realms of the SAME runtime that share the area get a task (`justStorageTaskKind`) that makes the
// StorageEvent and hands it to `justStorageEventDispatch` (BRG-06 points it at the global's dispatchEvent; nil = the
// event is made and dropped); other runtimes get the change through `JustWebStorageHost.onChange` and deliver it with
// `JustContext.deliverStorageEvent(_:)`.

import Foundation

// MARK: - Public API

/// Which area a Storage object fronts.
nonisolated public enum JustStorageKind: Sendable, Equatable {
    case local, session
}

/// One change to a storage area (HTML "broadcast"): what a `storage` event carries.
nonisolated public struct JustStorageChange: Sendable, Equatable {
    public var kind: JustStorageKind
    /// The document origin (`JustWebStorageOrigin.key(for:)`).
    public var origin: String
    /// The top-level browsing context (sessionStorage is per browsing context and origin).
    public var browsingContext: String
    /// nil = clear().
    public var key: String?
    public var oldValue: String?
    public var newValue: String?
    /// The changing document's URL (StorageEvent.url).
    public var url: String
    public init(kind: JustStorageKind, origin: String, browsingContext: String = "top", key: String?, oldValue: String?,
                newValue: String?, url: String) {
        self.kind = kind; self.origin = origin; self.browsingContext = browsingContext
        self.key = key; self.oldValue = oldValue; self.newValue = newValue; self.url = url
    }
}

/// Where a runtime's Web Storage lives. One object may serve many runtimes (stores are thread-safe).
nonisolated public final class JustWebStorageHost: @unchecked Sendable {
    /// The host every realm uses unless configured otherwise.
    public static let `default` = JustWebStorageHost()

    /// The persistent (localStorage) store for an origin; nil = no localStorage for it (SecurityError). Default: one
    /// in-memory store for every origin (the app installs its file-backed store).
    public var storeProvider: (_ origin: String) -> JustWebStorageStore?
    /// sessionStorage areas, keyed `"<browsing context> <origin>"`, area `session_storage`.
    public var sessionStore: JustWebStorageStore
    /// The origin of realms nobody configured (nil = opaque: the getters throw SecurityError). just-cli: "file://".
    public var defaultOrigin: String?
    /// Every change made through a Storage object of a runtime using this host (on that runtime's thread, after the
    /// change). For other runtimes / processes: deliver with `JustContext.deliverStorageEvent`. Realms of the same
    /// runtime are delivered by the engine.
    public var onChange: ((JustStorageChange) -> Void)?
    /// Tests / diagnostics: each in-runtime delivery (realm, event) before it is dispatched.
    var deliveryObserver: ((JustRealmPtr, JustValue) -> Void)?

    public static let sharedMemoryStore = JustMemoryWebStorage()

    public init(store: JustWebStorageStore? = nil, sessionStore: JustWebStorageStore? = nil) {
        let s = store ?? JustWebStorageHost.sharedMemoryStore
        storeProvider = { _ in s }
        self.sessionStore = sessionStore ?? JustMemoryWebStorage()
    }
}

nonisolated extension JustContext {
    /// Gives this realm a document for Web Storage: its origin (`JustWebStorageOrigin.key(for:)`; nil = opaque), the
    /// URL storage events report, the top-level browsing context (sessionStorage scope) and the host.
    public func configureWebStorage(origin: String?, url: String = "", browsingContext: String = "top",
                                    host: JustWebStorageHost = .default) {
        live()
        let st = justStorageRealmState(realm)
        st.origin = origin; st.url = url; st.browsingContext = browsingContext; st.host = host
        st.configured = true
    }

    /// The same for the document at `url`.
    public func configureWebStorage(url: URL, browsingContext: String = "top", host: JustWebStorageHost = .default) {
        configureWebStorage(origin: JustWebStorageOrigin.key(for: url), url: url.absoluteString,
                            browsingContext: browsingContext, host: host)
    }

    /// Fires a `storage` event for `change` at this realm when its document shares the area (same origin and, for
    /// sessionStorage, browsing context): makes the StorageEvent (storageArea = this realm's Storage object) and
    /// dispatches it. Returns the event (owned; release it) or nil when the realm does not share the area. Call from
    /// a task on the runtime thread.
    @discardableResult
    public func deliverStorageEvent(_ change: JustStorageChange) -> JustValue? {
        live()
        let saved = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, saved) }
        return justStorageDeliver(h, realm, change)
    }
}

// MARK: - Per-realm state

/// The realm's Web Storage document (on `JustHostState.storage`).
nonisolated final class JustStorageRealmState {
    var origin: String?
    var url = ""
    var browsingContext = "top"
    var host = JustWebStorageHost.default
    var configured = false
    /// Private-name symbols (owned) under which the global keeps its two Storage objects (traced with the global).
    var cacheSymbols: [JustValue] = [.undefined, .undefined]

    var effectiveOrigin: String? { configured ? origin : host.defaultOrigin }

    func release(_ h: JustHeapPtr) {
        for i in 0..<cacheSymbols.count { justFree(h, cacheSymbols[i]); cacheSymbols[i] = .undefined }
    }
}

nonisolated func justStorageRealmState(_ r: JustRealmPtr) -> JustStorageRealmState {
    let hs = justHostState(r)
    if let s = hs.storage { return s }
    let s = JustStorageRealmState()
    hs.storage = s
    return s
}

// MARK: - The area behind a Storage object

nonisolated final class JustStorageArea {
    let kind: JustStorageKind
    let store: JustWebStorageStore
    let storeOrigin: String          // the store's origin key (session: "<bc> <origin>")
    let areaName: String
    let origin: String
    let browsingContext: String
    let realmIndex: UInt8
    let orderKey: String

    init(kind: JustStorageKind, store: JustWebStorageStore, origin: String, browsingContext: String, realmIndex: UInt8) {
        self.kind = kind; self.store = store; self.origin = origin; self.browsingContext = browsingContext
        self.realmIndex = realmIndex
        storeOrigin = kind == .session ? "\(browsingContext) \(origin)" : origin
        areaName = kind == .session ? "session_storage" : "local_storage"
        orderKey = "\(UInt(bitPattern: ObjectIdentifier(store).hashValue)) \(storeOrigin) \(areaName)"
    }

    var count: Int { store.count(origin: storeOrigin, area: areaName) }
    func get(_ k: String) -> String? { store.getItem(k, origin: storeOrigin, area: areaName) }
    /// WebKit's key order (the replayed hash table; rebuilt when the store changed behind the engine's back).
    var keys: [String] { JustStorageOrders.shared.keys(self) }
}

/// The process-wide WebKit-order replay of every area (keyed by store identity, origin and area).
nonisolated final class JustStorageOrders: @unchecked Sendable {
    static let shared = JustStorageOrders()
    private let lock = NSLock()
    private struct Entry { var order: JustWebStorageOrder; var keys: [String]? }
    private var areas: [String: Entry] = [:]

    private func synced(_ a: JustStorageArea) -> Entry {
        let n = a.count
        if let e = areas[a.orderKey], e.order.count == n { return e }
        let e = Entry(order: JustWebStorageOrder(keys: a.store.keys(origin: a.storeOrigin, area: a.areaName)), keys: nil)
        areas[a.orderKey] = e
        return e
    }
    func keys(_ a: JustStorageArea) -> [String] {
        lock.lock(); defer { lock.unlock() }
        var e = synced(a)
        if let k = e.keys { return k }
        let k = e.order.keys
        e.keys = k
        areas[a.orderKey] = e
        return k
    }
    /// After a change through the engine: `added` = a new key was stored, `removed` = a key went, `cleared`.
    func note(_ a: JustStorageArea, added: String? = nil, removed: String? = nil, cleared: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        guard var e = areas[a.orderKey] else { return }        // not replayed yet: built on the next read
        if cleared { e.order.removeAll() }
        if let k = added { e.order.insert(k) }
        if let k = removed { e.order.remove(k) }
        e.keys = nil
        if e.order.count != a.count { areas[a.orderKey] = nil; return }   // someone else changed it too: rebuild
        areas[a.orderKey] = e
    }
    func forgetAll() { lock.lock(); areas.removeAll(); lock.unlock() }
}

// MARK: - Wrapper class

nonisolated let justStorageFinalize: JustFinalizeFn = { _, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    Unmanaged<JustStorageArea>.fromOpaque(p).release()
    o.pointee.a = 0
}

@inline(__always) nonisolated func justStorageAreaOf(_ o: UnsafeMutablePointer<JustObject>) -> JustStorageArea? {
    guard let p = justIDLPayload(o) else { return nil }
    return Unmanaged<JustStorageArea>.fromOpaque(p).takeUnretainedValue()
}

/// The realm's Storage object of `kind` (owned), made on first use; .exception (SecurityError) for an opaque origin
/// or an origin without a store. The current realm must be the global's.
nonisolated func justStorageObject(_ h: JustHeapPtr, _ kind: JustStorageKind) -> JustValue {
    let r = h.pointee.realm
    let st = justStorageRealmState(r)
    guard let origin = st.effectiveOrigin, origin != "null",
          let store = kind == .local ? st.host.storeProvider(origin) : st.host.sessionStore,
          let id = justIDLInterfaceId(h, "Storage") else {
        return justThrowDOMException(h, "SecurityError", "The operation is insecure.")
    }
    let slot = kind == .local ? 0 : 1
    var sym = st.cacheSymbols[slot]
    if !sym.isSymbol {
        sym = justNewSymbol(h, description: justNewStringASCII(h, kind == .local ? "localStorage" : "sessionStorage"), kind: 1)
        st.cacheSymbols[slot] = sym
    }
    let g = r.pointee.global
    let atom = sym.symPtr.pointee.atom
    var d = JustPropDesc()
    if justGetOwn(h, g, atom, &d) > 0 {
        let v = d.value; d.value = .undefined
        justFreePropDesc(h, &d)
        if v.isObj { return v }
        justFree(h, v)
    }
    let area = JustStorageArea(kind: kind, store: store, origin: origin, browsingContext: st.browsingContext,
                               realmIndex: r.pointee.index)
    let payload = Unmanaged.passRetained(area).toOpaque()
    let cls = justIDLWrapperClass(h, id, finalize: justStorageFinalize)
    if let ex = h.pointee.classes[Int(cls)].exotic, let he = justHostExotic(h, ex) {
        he.pointee.hooks.flags |= JustHostHookFlags.webkitNamedSet          // WebKit's put (see Runtime/Host.swift)
    }
    let v = justIDLNewWrapper(h, id, payload: payload, cls: cls)
    if v.isException { Unmanaged<JustStorageArea>.fromOpaque(payload).release(); return v }
    _ = justDefineValue(h, g, atom, justDupped(v), flags: 0)
    return v
}

// MARK: - Window accessors (lazy global entries, `JustIDLLazyWhat.hostAccessor`)

nonisolated let justStorageGlobalAccessors: [(name: String, getterName: String)] = [
    ("localStorage", "get localStorage"), ("sessionStorage", "get sessionStorage"),
]

/// `get localStorage` (magic 0) / `get sessionStorage` (magic 1).
nonisolated let justStorageGetterFn: JustNativeFn = { hp, this, _, _, callee in
    let h = justHeap(hp)
    let session = justMagic(callee) == 1
    let v = JustValue(bits: this)
    let r: JustRealmPtr
    if v.isUndefinedOrNull {
        guard let fr = h.pointee.realms[Int(justCallee(callee).pointee.realm)] else { return JustValue.undefined.bits }
        r = fr
    } else if v.isObj, let gr = h.pointee.realms[Int(v.objPtr.pointee.realm)], gr.pointee.global == v.objPtr {
        r = gr
    } else {
        return session ? justIDLThrowGetter(h, "Window", "sessionStorage") : justIDLThrowGetter(h, "Window", "localStorage")
    }
    let saved = h.pointee.realm
    if r != saved { justEnterRealm(h, r) }
    defer { if r != saved { justEnterRealm(h, saved) } }
    return justStorageObject(h, session ? .session : .local).bits
}

/// The accessor cell (getter only) a lazy `hostAccessor` entry stands for, in the current realm.
nonisolated func justStorageAccessorCell(_ h: JustHeapPtr, _ index: Int) -> JustValue {
    guard index < justStorageGlobalAccessors.count else { return .undefined }
    let g = justNewBuiltinFunction(h, justStorageGetterFn, name: justAtom(h, justStorageGlobalAccessors[index].getterName),
                                   length: 0, magic: Int16(index))
    return justNewAccessorCell(h, getter: g, setter: .undefined)
}

/// Puts localStorage / sessionStorage on the current realm's global ({E, C} getters; lazy entries unless `eager`).
nonisolated func justStorageInstall(_ h: JustHeapPtr, eager: Bool) {
    let g = h.pointee.realm.pointee.global
    for i in 0..<justStorageGlobalAccessors.count {
        let a = justAtom(h, justStorageGlobalAccessors[i].name)
        if eager {
            let cell = justStorageAccessorCell(h, i)
            let c = justAccessorCell(cell)
            let getter = justDupped(c.pointee.getter)
            justReleaseAccessorCell(h, cell)
            _ = justDefineAccessor(h, g, a, getter: getter, setter: .undefined, flags: JP.enumerable | JP.configurable)
        } else {
            justLazyGlobalReserve(h, g, a, UInt32(i) | JustIDLLazyWhat.hostAccessor << 16,
                                  flags: JP.enumerable | JP.configurable)
        }
    }
}

// MARK: - Storage impls (generated contract)

@inline(__always) nonisolated private func justStorageStr(_ h: JustHeapPtr, _ v: JustValue) -> String {
    justToSwiftString(h, v) ?? ""
}
@inline(__always) nonisolated private func justStorageValue(_ h: JustHeapPtr, _ s: String?) -> JustValue {
    guard let s else { return .null }
    return justNewString(h, s)
}
@inline(__always) nonisolated private func justStorageAtomString(_ h: JustHeapPtr, _ a: JustAtom) -> String {
    let v = justAtomToValue(h, a)
    defer { justFree(h, v) }
    return justToSwiftString(h, v) ?? ""
}

nonisolated func justImpl_Storage_get_length(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    guard let a = justStorageAreaOf(o) else { return 0 }
    return UInt32(clamping: a.count)
}

nonisolated func justImpl_Storage_key(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ index: UInt32) -> JustValue {
    guard let a = justStorageAreaOf(o) else { return .null }
    if Int(index) >= a.count { return .null }
    let k = a.keys
    return Int(index) < k.count ? justNewString(h, k[Int(index)]) : .null
}

nonisolated func justImpl_Storage_getItem(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ key: JustValue) -> JustValue {
    guard let a = justStorageAreaOf(o) else { return .null }
    return justStorageValue(h, a.get(justStorageStr(h, key)))
}

/// setItem: true = stored; false = exception pending (QuotaExceededError).
@discardableResult
nonisolated func justStorageSet(_ h: JustHeapPtr, _ a: JustStorageArea, _ key: String, _ value: String) -> Bool {
    let old: String?
    do {
        old = try a.store.setItem(value, forKey: key, origin: a.storeOrigin, area: a.areaName)
    } catch {
        justThrowDOMException(h, "QuotaExceededError", "The quota has been exceeded.")
        return false
    }
    if old == nil { JustStorageOrders.shared.note(a, added: key) }
    if old != value { justStorageBroadcast(h, a, key: key, oldValue: old, newValue: value) }
    return true
}

nonisolated func justStorageRemove(_ h: JustHeapPtr, _ a: JustStorageArea, _ key: String) {
    guard let old = a.store.removeItem(key, origin: a.storeOrigin, area: a.areaName) else { return }
    JustStorageOrders.shared.note(a, removed: key)
    justStorageBroadcast(h, a, key: key, oldValue: old, newValue: nil)
}

nonisolated func justImpl_Storage_setItem(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ key: JustValue, _ value: JustValue) {
    guard let a = justStorageAreaOf(o) else { return }
    justStorageSet(h, a, justStorageStr(h, key), justStorageStr(h, value))
}

nonisolated func justImpl_Storage_removeItem(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ key: JustValue) {
    guard let a = justStorageAreaOf(o) else { return }
    justStorageRemove(h, a, justStorageStr(h, key))
}

nonisolated func justImpl_Storage_clear(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    guard let a = justStorageAreaOf(o) else { return }
    guard a.store.clear(origin: a.storeOrigin, area: a.areaName) else { return }
    JustStorageOrders.shared.note(a, cleared: true)
    justStorageBroadcast(h, a, key: nil, oldValue: nil, newValue: nil)
}

/// Named getter: the item, `.uninitialized` when the key is not stored.
nonisolated func justImpl_Storage_namedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom) -> JustValue {
    guard let a = justStorageAreaOf(o), a.count > 0, let v = a.get(justStorageAtomString(h, atom)) else { return .uninitialized }
    return justNewString(h, v)
}

nonisolated func justImpl_Storage_namedKeys(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                            _ list: UnsafeMutablePointer<JustValueList>) -> Int32 {
    guard let a = justStorageAreaOf(o), a.count > 0 else { return 0 }
    for k in a.keys { justListAppend(h, &list.pointee, justNewString(h, k)) }
    return 0
}

nonisolated func justImpl_Storage_namedSet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom,
                                           _ value: JustValue) -> Int32 {
    guard let a = justStorageAreaOf(o) else { return 0 }
    return justStorageSet(h, a, justStorageAtomString(h, atom), justStorageStr(h, value)) ? 1 : -1
}

nonisolated func justImpl_Storage_namedDelete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom) -> Int32 {
    guard let a = justStorageAreaOf(o) else { return 0 }
    justStorageRemove(h, a, justStorageAtomString(h, atom))
    return 1
}

// MARK: - StorageEvent

/// The payload of a StorageEvent wrapper. The Event part (type / flags) lives here until BRG-06's Event record takes
/// it over (StorageEvent : Event).
nonisolated final class JustStorageEventRecord {
    var type = ""
    var bubbles = false
    var cancelable = false
    var composed = false
    var key: String?
    var oldValue: String?
    var newValue: String?
    var url = ""
    var storageArea = JustRetained(bits: JustValue.null.bits)   // owned Storage wrapper or null
}

nonisolated let justStorageEventFinalize: JustFinalizeFn = { hp, op in
    let o = op.assumingMemoryBound(to: JustObject.self)
    guard let p = justHostPayload(o) else { return }
    let r = Unmanaged<JustStorageEventRecord>.fromOpaque(p).takeRetainedValue()
    r.storageArea.release(justHeap(hp))
    o.pointee.a = 0
}
nonisolated let justStorageEventTrace: JustTraceFn = { _, op, visit, ctx in
    guard let p = justHostPayload(op.assumingMemoryBound(to: JustObject.self)) else { return }
    Unmanaged<JustStorageEventRecord>.fromOpaque(p).takeUnretainedValue().storageArea.trace(visit, ctx)
}
@inline(__always) nonisolated func justStorageEventRecord(_ o: UnsafeMutablePointer<JustObject>) -> JustStorageEventRecord? {
    guard let p = justIDLPayload(o) else { return nil }
    return Unmanaged<JustStorageEventRecord>.fromOpaque(p).takeUnretainedValue()
}

/// A new StorageEvent wrapper (owned) in the current realm, or .exception.
nonisolated func justNewStorageEvent(_ h: JustHeapPtr, _ rec: JustStorageEventRecord, newTarget: JustValue = .undefined) -> JustValue {
    guard let id = justIDLInterfaceId(h, "StorageEvent") else { return justThrow(h, .typeError, "Illegal constructor") }
    let cls = justIDLWrapperClass(h, id, finalize: justStorageEventFinalize, trace: justStorageEventTrace)
    let payload = Unmanaged.passRetained(rec).toOpaque()
    let v = justIDLNewWrapper(h, id, payload: payload, cls: cls, newTarget: newTarget)
    if v.isException {
        let r = Unmanaged<JustStorageEventRecord>.fromOpaque(payload).takeRetainedValue()
        r.storageArea.release(h)
    }
    return v
}

@inline(__always) nonisolated private func justStorageOptString(_ h: JustHeapPtr, _ v: JustValue) -> String? {
    v.isString ? justToSwiftString(h, v) : nil
}

nonisolated func justImpl_StorageEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                   _ d: JustIDLDict_StorageEventInit) -> JustValue {
    let r = JustStorageEventRecord()
    r.type = justStorageStr(h, type)
    r.key = justStorageOptString(h, d.key)
    r.oldValue = justStorageOptString(h, d.oldValue)
    r.newValue = justStorageOptString(h, d.newValue)
    r.url = d.url.isString ? justStorageStr(h, d.url) : ""
    if let s = d.storageArea { r.storageArea = .retain(.obj(s)) }
    // EventInit (bubbles / cancelable / composed) is read by BRG-06's Event part.
    return justNewStorageEvent(h, r, newTarget: newTarget)
}

nonisolated func justImpl_StorageEvent_initStorageEvent(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ type: JustValue,
                                                        _ bubbles: Bool, _ cancelable: Bool, _ key: JustValue, _ oldValue: JustValue,
                                                        _ newValue: JustValue, _ url: JustValue,
                                                        _ storageArea: UnsafeMutablePointer<JustObject>?) {
    guard let r = justStorageEventRecord(o) else { return }
    // Event.initEvent's "dispatch flag set -> return" check joins with BRG-06.
    r.type = justStorageStr(h, type)
    r.bubbles = bubbles; r.cancelable = cancelable
    r.key = justStorageOptString(h, key)
    r.oldValue = justStorageOptString(h, oldValue)
    r.newValue = justStorageOptString(h, newValue)
    r.url = justStorageStr(h, url)
    let old = r.storageArea
    r.storageArea = storageArea.map { .retain(.obj($0)) } ?? JustRetained(bits: JustValue.null.bits)
    var o2 = old; o2.release(h)
}

nonisolated func justImpl_StorageEvent_get_key(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justStorageValue(h, justStorageEventRecord(o)?.key)
}
nonisolated func justImpl_StorageEvent_get_oldValue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justStorageValue(h, justStorageEventRecord(o)?.oldValue)
}
nonisolated func justImpl_StorageEvent_get_newValue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justStorageValue(h, justStorageEventRecord(o)?.newValue)
}
nonisolated func justImpl_StorageEvent_get_url(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justStorageEventRecord(o)?.url ?? "")
}
nonisolated func justImpl_StorageEvent_get_storageArea(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justStorageEventRecord(o)?.storageArea.value ?? .null)
}

/// The type of a StorageEvent made by the engine or the host (until BRG-06 exposes Event.type).
nonisolated func justStorageEventType(_ v: JustValue) -> String? {
    guard v.isObj, let r = justStorageEventRecord(v.objPtr) else { return nil }
    return r.type
}

// MARK: - Broadcast and delivery

/// BRG-06: dispatches a `storage` event at realm `r`'s global (current realm = r). nil until Event / EventTarget
/// exist: the event is made and dropped.
nonisolated(unsafe) var justStorageEventDispatch: ((JustHeapPtr, JustRealmPtr, JustValue) -> Void)? = nil

/// The host task kind of in-runtime storage-event deliveries.
nonisolated let justStorageTaskKind: UInt16 = 12

nonisolated final class JustStorageTaskBox {
    let realmIndex: UInt8
    let change: JustStorageChange
    init(_ r: UInt8, _ c: JustStorageChange) { realmIndex = r; change = c }
}

nonisolated let justStorageTaskHandler: JustTaskHandler = { hp, _, payload, run in
    guard let payload else { return }
    let box = Unmanaged<JustStorageTaskBox>.fromOpaque(payload).takeRetainedValue()
    guard run else { return }
    let h = justHeap(hp)
    guard let r = h.pointee.realms[Int(box.realmIndex)] else { return }
    let saved = h.pointee.realm
    justEnterRealm(h, r)
    defer { justEnterRealm(h, saved) }
    if let ev = justStorageDeliver(h, r, box.change) { justFree(h, ev) }
}

/// HTML §12.2.1 broadcast: the host hook, then a task for every OTHER realm of this runtime whose document shares the
/// area (same origin and store; session: same browsing context too).
nonisolated func justStorageBroadcast(_ h: JustHeapPtr, _ a: JustStorageArea, key: String?, oldValue: String?, newValue: String?) {
    let src = h.pointee.realms[Int(a.realmIndex)]
    let st = src.map { justStorageRealmState($0) }
    let change = JustStorageChange(kind: a.kind, origin: a.origin, browsingContext: a.browsingContext, key: key,
                                   oldValue: oldValue, newValue: newValue, url: st?.url ?? "")
    st?.host.onChange?(change)
    var registered = false
    for i in 0..<256 where i != Int(a.realmIndex) {
        guard let r = h.pointee.realms[i], let other = justHostStateIfAny(r)?.storage,
              justStorageShares(other, change, store: a.store) else { continue }
        if !registered { justSetTaskHandler(h, kind: justStorageTaskKind, justStorageTaskHandler); registered = true }
        justPostTask(h, kind: justStorageTaskKind, payload: Unmanaged.passRetained(JustStorageTaskBox(UInt8(i), change)).toOpaque())
    }
}

nonisolated private func justStorageShares(_ st: JustStorageRealmState, _ c: JustStorageChange, store: JustWebStorageStore?) -> Bool {
    guard let origin = st.effectiveOrigin, origin == c.origin else { return false }
    switch c.kind {
    case .session:
        return st.browsingContext == c.browsingContext && (store == nil || st.host.sessionStore === store!)
    case .local:
        guard let store else { return true }
        return st.host.storeProvider(origin) === store
    }
}

/// Makes the `storage` event for `change` in realm `r` (current) and dispatches it; nil when r does not share the
/// area. Owned result.
nonisolated func justStorageDeliver(_ h: JustHeapPtr, _ r: JustRealmPtr, _ change: JustStorageChange) -> JustValue? {
    guard let st = justHostStateIfAny(r)?.storage ?? (justStorageRealmState(r).effectiveOrigin != nil ? justStorageRealmState(r) : nil),
          justStorageShares(st, change, store: nil),
          justIDLInterfaceId(h, "StorageEvent") != nil else { return nil }
    let area = justStorageObject(h, change.kind)
    if area.isException { justFree(h, justTakeException(h)); return nil }
    let rec = JustStorageEventRecord()
    rec.type = "storage"
    rec.key = change.key; rec.oldValue = change.oldValue; rec.newValue = change.newValue; rec.url = change.url
    rec.storageArea = JustRetained(bits: area.bits)          // takes the reference justStorageObject returned
    let ev = justNewStorageEvent(h, rec)
    if ev.isException { justFree(h, justTakeException(h)); return nil }
    st.host.deliveryObserver?(r, ev)
    justStorageEventDispatch?(h, r, ev)
    return ev
}
