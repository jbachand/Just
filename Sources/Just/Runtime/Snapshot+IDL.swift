// Snapshot+IDL.swift — DOM-16 (WD-14): startup with zero boot evaluation, the pre-warm list, pre-warmed realm and
// runtime pools, and the user-global snapshot (JUST_ENGINE.md §9c rule 4, §10, §11b startup row).
//
// Boot evaluates nothing: a realm is the table-driven builtins (Swift natives, BLT-00) plus the web surface as kind-lazy
// global entries over the static `JustIDLTable` (DOM-15); no JS source is compiled at realm creation
// (`justSourceCompiles` counts every compile, StartupTests asserts it does not move). What is left is moving work off
// the navigation's critical path:
//
//   * PRE-WARM LIST (`JustOptions.prewarm`, names): after the web surface, each named global is materialised and, for
//     an IDL interface, its prototype made and reified (`justPrewarm`). The host app names what every page touches;
//     an SDK host names nothing. Runs on every realm the runtime makes (pooled ones included).
//   * REALM POOL (`JustRuntime.prewarmRealms(_:)`): realms built ahead (idle time, before a navigation) on the runtime's
//     own heap; `JustContext.newRealm()` takes one if any (else builds as before). A pooled realm is identical to a
//     fresh one (it has run nothing).
//   * RUNTIME POOL (`JustRuntimePool`): whole runtimes built on a background thread; `take()` adopts the heap on the
//     calling thread (`justHeapAdoptCurrentThread`). A runtime is used by one thread at a time; the pool's lock is the
//     hand-off.
//   * USER-GLOBAL SNAPSHOT (behaviour of JeffJS's Environment/JeffJSGlobalSnapshot.swift, native here, no script):
//     `JustContext.snapshotUserGlobals()` serialises the global's own data properties that are not in the realm's
//     baseline to JeffJS's tagged JSON tree (u n b num s bi ref date rx map set a hole o; functions, symbols,
//     getters and class instances skipped with their path and reason); `restoreUserGlobals(from:)` writes them back
//     (no code replayed); `clearUserGlobals()` deletes them. Baseline = the names a fresh realm of the same
//     `globalScope` has (computed once per process, from a scratch realm), or what `markUserGlobalBaseline()` saw
//     (the host calls it after its own page setup, as JeffJS captured its baseline at the end of env init).

import Foundation

/// Every JS source compile (script, module, eval, Function) in the process. Diagnostic: the zero-boot-evaluation test.
nonisolated(unsafe) var justSourceCompiles = 0

/// Runtime-side DOM-16 state (one per `JustRuntime`).
nonisolated final class JustStartupState {
    var realmPool: [JustRealmPtr] = []
    var baselines: [UInt8: Set<String>] = [:]          // realm index -> names marked by markUserGlobalBaseline()
}

// MARK: - Pre-warm

/// Materialises the named globals of the current realm and reifies the prototypes of the named IDL interfaces.
/// Unknown names are ignored. Runs natives only (lazy entries and interface objects are made in Swift).
nonisolated func justPrewarm(_ h: JustHeapPtr, _ names: [String]) {
    if names.isEmpty { return }
    let g = h.pointee.realm.pointee.global
    for n in names {
        let a = justAtom(h, n)
        if justShapeFind(g.pointee.shape, a) >= 0 {
            let s = g.pointee.shape, i = justShapeFind(s, a)
            if UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindLazy { justLazyMaterializeEntry(h, g, i) }
        }
        guard let c = justIDLCache(h) else { continue }
        for id in 0..<c.pointee.count {
            let row = justIDLInterfaceRow(c, id)
            guard row.pointee.name.withUTF8Buffer({ String(decoding: $0, as: UTF8.self) }) == n else { continue }
            if row.pointee.flags & (JustIDLFlags.namespace | JustIDLFlags.callbackInterface) == 0 {
                justLazyReifyNow(h, justIDLPrototype(h, id))
            }
            break
        }
    }
}

/// A new realm of `rt`'s heap with the runtime's web surface and pre-warm list (the current realm is kept).
nonisolated func justRuntimeMakeRealm(_ rt: JustRuntime) -> JustRealmPtr {
    let h = rt.heap
    let saved = h.pointee.realm
    defer { justEnterRealm(h, saved) }
    let r = justRealmCreate(h)
    justEnterRealm(h, r)
    justInstallWebSurface(h, scope: rt.options.globalScope, sink: rt.consoleSink,
                          features: rt.options.effectiveWebFeatures)   // BRG-01/03, HOST-03
    justPrewarm(h, rt.options.prewarm)
    return r
}

nonisolated extension JustRuntime {
    /// Builds realms ahead so the next `count` `newRealm()` calls only hand one out. Call when idle (before a
    /// navigation, after the previous page settled), on the runtime thread with no script running. Tops the pool up
    /// to `count`; returns how many it built.
    @discardableResult
    public func prewarmRealms(_ count: Int) -> Int {
        precondition(!isTornDown, "JustRuntime: prewarmRealms after teardown")
        precondition(depth == 0, "JustRuntime.prewarmRealms while a script is running")
        justAssertOwner(heap)
        var made = 0
        while startup.realmPool.count < count {
            startup.realmPool.append(justRuntimeMakeRealm(self))
            made += 1
        }
        return made
    }

    /// Realms waiting in the pool.
    public var prewarmedRealmCount: Int { startup.realmPool.count }

    func takePrewarmedRealm() -> JustRealmPtr? {
        startup.realmPool.isEmpty ? nil : startup.realmPool.removeFirst()
    }
}

// MARK: - Runtime pool

/// Runtimes built ahead of a navigation on a background thread. `take()` hands one to the calling thread (or builds
/// one there when none is ready). Each runtime belongs to one thread at a time; until taken, nothing touches it.
public nonisolated final class JustRuntimePool: @unchecked Sendable {
    public let options: JustOptions
    private let lock = NSLock()
    private var ready: [JustRuntime] = []
    private var building = 0
    private let queue = DispatchQueue(label: "just.runtime-pool", qos: .utility)

    public init(options: JustOptions = .init()) {
        self.options = options
        justStartupGlobalsReady()
    }

    /// Runtimes ready to take.
    public var readyCount: Int { lock.lock(); defer { lock.unlock() }; return ready.count }

    /// Starts building runtimes in the background until `count` are ready or being built. Returns at once.
    public func fill(_ count: Int = 1) {
        lock.lock()
        let need = max(0, count - ready.count - building)
        building += need
        lock.unlock()
        for _ in 0..<need {
            queue.async { [self] in
                let rt = JustRuntime(options: options)
                justHeapReleaseCurrentThread(rt.heap)
                lock.lock(); ready.append(rt); building -= 1; lock.unlock()
            }
        }
    }

    /// Waits for the background builds started so far (tests; a host never needs to).
    public func waitUntilFilled() { queue.sync {} }

    /// A runtime owned by the calling thread: a pooled one (adopted), else a new one built here.
    public func take() -> JustRuntime {
        lock.lock()
        let rt = ready.isEmpty ? nil : ready.removeFirst()
        lock.unlock()
        guard let rt else { return JustRuntime(options: options) }
        justHeapAdoptCurrentThread(rt.heap)
        return rt
    }

    /// Tears down the pooled runtimes on the calling thread (call when the pool is no longer wanted).
    public func drain() {
        waitUntilFilled()
        lock.lock()
        let all = ready
        ready.removeAll()
        lock.unlock()
        for rt in all { justHeapAdoptCurrentThread(rt.heap); rt.teardown() }
    }

    deinit {
        for rt in ready { justHeapAdoptCurrentThread(rt.heap); rt.teardown() }
    }
}

/// Process-wide hooks the web surface sets lazily on first install, set once here on the calling thread so background
/// builds only read them.
nonisolated func justStartupGlobalsReady() {
    if justEventSignalHooks == nil {
        justEventSignalHooks = JustEventSignalHooks(isAborted: { justAbortSignalIsAborted($0) },
                                                    addAbortStep: { _, s, f in justAbortSignalAddAlgorithm(s, f) })
    }
}

// MARK: - User-global snapshot

nonisolated private let justPristineLock = NSLock()
nonisolated(unsafe) private var justPristineNames: [JustGlobalScope: Set<String>] = [:]

/// String keys of `g`'s shape (no lazy entry materialised).
nonisolated func justGlobalKeyNames(_ h: JustHeapPtr, _ g: UnsafeMutablePointer<JustObject>) -> [String] {
    let s = g.pointee.shape
    var out: [String] = []
    for i in 0..<s.pointee.count {
        let a = justShapeKeyAt(s, i)
        if a != 0, justAtomKind(h, a) == .string { out.append(justAtomToSwiftString(h, a)) }
    }
    return out
}

/// The global names a fresh realm of `scope` has (once per process, from a scratch realm of `h`).
nonisolated func justPristineGlobalNames(_ h: JustHeapPtr, scope: JustGlobalScope) -> Set<String> {
    justPristineLock.lock()
    if let s = justPristineNames[scope] { justPristineLock.unlock(); return s }
    justPristineLock.unlock()
    let saved = h.pointee.realm
    let r = justRealmCreate(h)
    justEnterRealm(h, r)
    justInstallMath(h)                    // JustRuntime's primary realm has these natives (__mark) too
    justInstallWebSurface(h, scope: scope, sink: nil)
    let names = Set(justGlobalKeyNames(h, r.pointee.global))
    justEnterRealm(h, saved)
    justHostStateDestroy(r)
    justRealmDestroy(h, r)
    _ = justRunCycleCollector(h)          // the scratch realm's intrinsic cycles
    justPristineLock.lock(); justPristineNames[scope] = names; justPristineLock.unlock()
    return names
}

/// Result of `JustContext.snapshotUserGlobals()` (JeffJS's `JeffJSSnapshotResult`).
public nonisolated struct JustSnapshotResult: Sendable {
    /// JSON blob for `restoreUserGlobals(from:)`.
    public let json: String
    /// User keys whose values could not be serialized: (property path, reason), e.g. ("t", "function").
    public let skipped: [(key: String, why: String)]
}

nonisolated extension JustContext {
    private func userBaseline() -> Set<String> {
        if let b = runtime.startup.baselines[realm.pointee.index] { return b }
        return justPristineGlobalNames(h, scope: runtime.options.globalScope)
    }

    /// Records the realm's current global names as its baseline: properties added later are the "user globals"
    /// (call after the host's own setup of the page).
    public func markUserGlobalBaseline() {
        live()
        runtime.startup.baselines[realm.pointee.index] = Set(justGlobalKeyNames(h, realm.pointee.global))
    }

    /// The user-added global data properties as a JSON blob (JeffJS's tagged tree). No script runs except the
    /// getters of RegExp `source` / `flags` and the realm's Date / Map / Set / Object.prototype.toString methods.
    public func snapshotUserGlobals() -> JustSnapshotResult {
        live()
        runtime.depth += 1; defer { runtime.depth -= 1 }
        let previous = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, previous) }
        let base = userBaseline()
        let w = JustSnapshotWriter(ctx: self, h: h)
        defer { w.releaseHeld() }
        var keys: [String: Any] = [:]
        let g = realm.pointee.global
        for name in justGlobalKeyNames(h, g) where !base.contains(name) {
            let a = justAtom(h, name)
            let s = g.pointee.shape, i = justShapeFind(s, a)
            if i < 0 || UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindLazy { continue }
            var d = JustPropDesc()
            guard justGetOwn(h, g, a, &d) == 1 else { continue }
            if d.flags & JP.hasValue == 0 { justFreePropDesc(h, &d); w.skipped.append((name, "getter")); continue }
            let v = d.value; d.value = .undefined
            justFreePropDesc(h, &d)
            w.held.append(v)
            if let node = w.ser(v, name) { keys[name] = node }
        }
        let out: [String: Any] = ["keys": keys, "skipped": w.skipped.map { ["key": $0.0, "why": $0.1] }]
        let data = (try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])) ?? Data()
        let json = String(decoding: data, as: UTF8.self)
        return JustSnapshotResult(json: json.isEmpty ? "{\"keys\":{},\"skipped\":[]}" : json, skipped: w.skipped)
    }

    /// Writes the globals of a `snapshotUserGlobals()` blob back onto this realm's global; returns how many top-level
    /// keys were set. Objects shared or cyclic in the snapshot are shared again. A malformed blob restores 0.
    @discardableResult
    public func restoreUserGlobals(from json: String) -> Int {
        live()
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? [String: Any],
              let keys = root["keys"] as? [String: Any] else { return 0 }
        runtime.depth += 1; defer { runtime.depth -= 1 }
        let previous = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, previous) }
        let r = JustSnapshotReader(ctx: self, h: h)
        defer { r.releaseAll() }
        for (_, node) in keys { r.alloc(node) }
        var restored = 0
        for name in keys.keys.sorted() {
            let v = r.resolve(keys[name])
            if justSet(h, realm.pointee.global, justAtom(h, name), v, flags: 0) >= 0 { restored += 1 }
            else { justFree(h, justTakeException(h)) }
        }
        return restored
    }

    /// Deletes every global property not in the baseline; returns how many were deleted.
    @discardableResult
    public func clearUserGlobals() -> Int {
        live()
        let previous = h.pointee.realm
        justEnterRealm(h, realm)
        defer { justEnterRealm(h, previous) }
        let base = userBaseline()
        var n = 0
        for name in justGlobalKeyNames(h, realm.pointee.global) where !base.contains(name) {
            let rc = justDelete(h, realm.pointee.global, justAtom(h, name))
            if rc == 1 { n += 1 } else if rc < 0 { justFree(h, justTakeException(h)) }
        }
        return n
    }
}

/// Serializer state (JeffJS serializeScript's `ser`, `seen`, `skipped`, `nextId`).
nonisolated private final class JustSnapshotWriter {
    let ctx: JustContext, h: JustHeapPtr
    var skipped: [(String, String)] = []
    var held: [JustValue] = []                 // owned values read during the walk (kept alive until the end)
    var seen: [UnsafeMutableRawPointer: Int] = [:]
    var nextId = 0
    init(ctx: JustContext, h: JustHeapPtr) { self.ctx = ctx; self.h = h }

    func releaseHeld() { for v in held { justFree(h, v) }; held.removeAll() }

    /// Owned result of calling the realm's intrinsic `proto.name` on `v` (exceptions become undefined).
    private func callIntrinsic(_ i: JustIntrinsic, _ name: String, _ v: JustValue, _ args: [JustValue] = []) -> JustValue {
        let f = justGetV(h, justIntrinsic(h, i), justAtom(h, name))
        defer { justFree(h, f) }
        let r = ctx.call(f, this: v, args: args)
        if r.isException { justFree(h, justTakeException(h)); return .undefined }
        held.append(r)
        return r
    }
    private func tag(_ v: JustValue) -> String {
        ctx.string(of: callIntrinsic(.objectProto, "toString", v)).map { String($0.dropFirst(8).dropLast()) } ?? "Object"
    }
    private func number(_ d: Double) -> Any {
        if d.isNaN { return "NaN" }
        if d.isInfinite { return d > 0 ? "Inf" : "-Inf" }
        return NSNumber(value: d)
    }

    func ser(_ v: JustValue, _ path: String) -> Any? {
        switch v.kind {
        case .undefined, .exception: return ["t": "u"]
        case .null: return ["t": "n"]
        case .bool: return ["t": "b", "v": v.boolValue]
        case .number: return ["t": "num", "v": number(v.number)]
        case .string: return ["t": "s", "v": ctx.string(of: v) ?? ""]
        case .bigint: return ["t": "bi", "v": ctx.string(of: v) ?? "0"]
        case .symbol: skipped.append((path, "symbol")); return nil
        case .object: break
        }
        if justIsCallable(h, v) { skipped.append((path, "function")); return nil }
        let key = UnsafeMutableRawPointer(v.objPtr)
        if let id = seen[key] { return ["t": "ref", "id": id] }
        let cls = ctx.classOf(v)
        func newId() -> Int { let id = nextId; nextId += 1; seen[key] = id; return id }
        if cls == .date {
            let id = newId()
            return ["t": "date", "id": id, "v": number(ctx.toDouble(callIntrinsic(.dateProto, "getTime", v)) ?? .nan)]
        }
        if cls == .regexp {
            let id = newId()
            let src = justGetV(h, v, justAtom(h, "source")), flg = justGetV(h, v, justAtom(h, "flags"))
            held.append(src); held.append(flg)
            return ["t": "rx", "id": id, "src": ctx.string(of: src) ?? "(?:)", "flg": ctx.string(of: flg) ?? ""]
        }
        if cls == .map || cls == .set {
            let id = newId()
            let from = justGetV(h, justIntrinsic(h, .arrayCtor), justAtom(h, "from"))
            defer { justFree(h, from) }
            let list = ctx.call(from, this: justIntrinsic(h, .arrayCtor), args: [v])
            if list.isException { justFree(h, justTakeException(h)); return ["t": cls == .map ? "map" : "set", "id": id, "e": []] }
            held.append(list)
            var e: [Any] = []
            for i in 0..<(ctx.arrayLength(list) ?? 0) {
                let item = ctx.get(list, index: UInt32(i)); held.append(item)
                if cls == .map {
                    let k = ctx.get(item, index: 0), val = ctx.get(item, index: 1)
                    held.append(k); held.append(val)
                    let ks = ser(k, path + "<key>"), vs = ser(val, path + "<val>")
                    if let ks, let vs { e.append([ks, vs]) }
                } else if let sv = ser(item, path + "<elem>") { e.append(sv) }
            }
            return ["t": cls == .map ? "map" : "set", "id": id, "e": e]
        }
        if justIsArray(h, v) == 1 {
            let id = newId()
            var arr: [Any] = []
            for i in 0..<(ctx.arrayLength(v) ?? 0) {
                var d = JustPropDesc()
                if justGetOwn(h, v.objPtr, justAtom(h, String(i)), &d) != 1 { arr.append(["t": "hole"]); continue }
                justFreePropDesc(h, &d)
                let item = ctx.get(v, index: UInt32(i))
                if item.isException { justFree(h, justTakeException(h)); arr.append(["t": "u"]); continue }
                held.append(item)
                arr.append(ser(item, path + "[\(i)]") ?? ["t": "u"])
            }
            return ["t": "a", "id": id, "v": arr]
        }
        let proto = justGetPrototypeOf(h, v.objPtr)
        let plain = proto.isNull || (proto.isObj && proto.objPtr == justIntrinsicObject(h, .objectProto))
        justFree(h, proto)
        if !plain { skipped.append((path, "class:" + tag(v))); return nil }
        let id = newId()
        var props: [String: Any] = [:]
        var keys = JustValueList(ptr: nil, count: 0, cap: 0)
        defer { justListFree(h, &keys) }
        guard justOwnKeys(h, v.objPtr, .strings, &keys) else { justFree(h, justTakeException(h)); return ["t": "o", "id": id, "v": props] }
        for k in 0..<keys.count {
            let kv = keys.ptr.unsafelyUnwrapped[k]
            let name = ctx.string(of: kv) ?? ""
            var d = JustPropDesc()
            guard justGetOwn(h, v.objPtr, justToPropertyKey(h, kv), &d) == 1 else { continue }
            if d.flags & JP.hasValue == 0 { justFreePropDesc(h, &d); continue }       // getters / setters are skipped
            let pv = d.value; d.value = .undefined
            justFreePropDesc(h, &d)
            held.append(pv)
            if let sv = ser(pv, path + "." + name) { props[name] = sv }
        }
        return ["t": "o", "id": id, "v": props]
    }
}

/// Restore state (JeffJS restoreScript's `alloc` / `resolve` passes, `byId`).
nonisolated private final class JustSnapshotReader {
    let ctx: JustContext, h: JustHeapPtr
    var byId: [Int: JustValue] = [:]           // owned shells
    init(ctx: JustContext, h: JustHeapPtr) { self.ctx = ctx; self.h = h }

    func releaseAll() { for (_, v) in byId { justFree(h, v) }; byId.removeAll() }

    private func construct(_ i: JustIntrinsic, _ args: [JustValue]) -> JustValue {
        let r = ctx.construct(justIntrinsic(h, i), args: args)
        for a in args { justFree(h, a) }
        if r.isException { justFree(h, justTakeException(h)); return ctx.makeObject() }
        return r
    }
    private func num(_ x: Any?) -> Double {
        if let s = x as? String { return s == "NaN" ? .nan : s == "Inf" ? .infinity : s == "-Inf" ? -.infinity : .nan }
        return (x as? NSNumber)?.doubleValue ?? .nan
    }

    func alloc(_ node: Any?) {
        guard let n = node as? [String: Any], let t = n["t"] as? String else { return }
        let id = (n["id"] as? NSNumber)?.intValue ?? -1
        switch t {
        case "a":
            let items = n["v"] as? [Any] ?? []
            byId[id] = ctx.makeArray(capacity: items.count)
            items.forEach { alloc($0) }
        case "o":
            byId[id] = ctx.makeObject()
            (n["v"] as? [String: Any] ?? [:]).values.forEach { alloc($0) }
        case "date": byId[id] = construct(.dateCtor, [justNumber(num(n["v"]))])
        case "rx":
            let src = ctx.string(n["src"] as? String ?? ""), flg = ctx.string(n["flg"] as? String ?? "")
            let r = ctx.construct(justIntrinsic(h, .regexpCtor), args: [src, flg])
            justFree(h, src); justFree(h, flg)
            if r.isException { justFree(h, justTakeException(h)); byId[id] = construct(.regexpCtor, []) } else { byId[id] = r }   // JeffJS: new RegExp('')
        case "map":
            byId[id] = construct(.mapCtor, [])
            for p in n["e"] as? [Any] ?? [] { (p as? [Any])?.forEach { alloc($0) } }
        case "set":
            byId[id] = construct(.setCtor, [])
            (n["e"] as? [Any] ?? []).forEach { alloc($0) }
        default: break
        }
    }

    /// Owned value of `node`.
    func resolve(_ node: Any?) -> JustValue {
        guard let n = node as? [String: Any], let t = n["t"] as? String else { return .undefined }
        let shell: JustValue? = (n["id"] as? NSNumber).flatMap { byId[$0.intValue] }
        switch t {
        case "n": return .null
        case "b": return .bool((n["v"] as? NSNumber)?.boolValue ?? false)
        case "s": return ctx.string(n["v"] as? String ?? "")
        case "num": return justNumber(num(n["v"]))
        case "bi":
            let f = justIntrinsic(h, .bigintCtor)
            let s = ctx.string(n["v"] as? String ?? "0")
            let r = ctx.call(f, this: .undefined, args: [s])
            justFree(h, s)
            if r.isException { justFree(h, justTakeException(h)); return .undefined }
            return r
        case "ref", "date", "rx": return shell.map { justDupped($0) } ?? .undefined
        case "a":
            guard let arr = shell else { return .undefined }
            for (i, item) in (n["v"] as? [Any] ?? []).enumerated() { ctx.set(arr, index: UInt32(i), resolve(item)) }
            return justDupped(arr)
        case "o":
            guard let o = shell else { return .undefined }
            let props = n["v"] as? [String: Any] ?? [:]
            for k in props.keys.sorted() { ctx.set(o, k, resolve(props[k])) }
            return justDupped(o)
        case "map", "set":
            guard let m = shell else { return .undefined }
            let isMap = t == "map"
            let f = justGetV(h, justIntrinsic(h, isMap ? .mapProto : .setProto), justAtom(h, isMap ? "set" : "add"))
            defer { justFree(h, f) }
            for e in n["e"] as? [Any] ?? [] {
                let args: [JustValue]
                if isMap { let p = e as? [Any] ?? []; args = [resolve(p.first), resolve(p.count > 1 ? p[1] : nil)] }
                else { args = [resolve(e)] }
                let r = ctx.call(f, this: m, args: args)
                if r.isException { justFree(h, justTakeException(h)) } else { justFree(h, r) }
                for a in args { justFree(h, a) }
            }
            return justDupped(m)
        default: return .undefined
        }
    }
}
