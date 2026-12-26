// HostFunctions.swift — registerNativeFunction (D108). Swift closures registered as JS functions live in a
// per-realm table keyed by index; the JS function is the one shared native `justHostTrampoline` with that
// index in data slot 0. The closure is never captured by an engine record, so the collector never has to
// trace Swift state, and a function that outlives its context simply throws.

import Foundation

/// One registered closure. `ctx` is unowned: the table must not keep a context (or its runtime) alive;
/// `JustContext.deinit` and `JustRuntime.teardown` clear `body` first.
nonisolated final class JustHostFunction {
    unowned(unsafe) var ctx: JustContext?
    var body: ((JustContext, JustValue, UnsafeBufferPointer<JustValue>) -> JustValue)?
    init(_ ctx: JustContext, _ body: @escaping (JustContext, JustValue, UnsafeBufferPointer<JustValue>) -> JustValue) {
        self.ctx = ctx; self.body = body
    }
}

/// Swift-side state of one realm (`JustRealm.host`, D106). DOM/SDK services extend this class.
nonisolated final class JustHostState {
    var functions: ContiguousArray<JustHostFunction> = []
    /// CORE-22: the realm's module map + loader hooks (Runtime/Module.swift); nil until modules are used.
    var modules: JustModuleRegistry?
    /// BRG-17: the realm's HTML module loader (Host/ModuleLoader.swift); nil until installed.
    var moduleLoader: JustModuleLoaderState?
    /// BRG-03: console counters / timers / groups + the realm's sink (DOM/Console.swift); nil until used.
    var consoleState: JustConsoleState?
    /// BRG-05b: the embedder's blob URL store behind URL.createObjectURL / revokeObjectURL (DOM/URL.swift); nil = none.
    var blobURLHost: JustBlobURLHost?
    /// BRG-09: the base URL relative Request / Response.redirect URLs resolve against (`JustContext.baseURL`).
    var fetchBaseURL: String?
    /// BRG-06: event path provider, time origin, current event (DOM/Events.swift); nil until used.
    var eventState: JustEventRealmState?
    var navigationTiming: JustLegacyNavigationTiming?
    /// Paint Timing: paints the host reported (`JustContext.recordPaintTiming`, DOM/PaintTiming.swift), in order.
    var paintTimings: [(name: String, epochMilliseconds: Double)] = []
    var promiseRejectionToken: UInt32 = 0
    /// BRG-19: the realm's Window host side (Page/HostWindow.swift); nil until used.
    var window: JustHostWindow?
    /// DOM-19: the realm's host document, node wrapper map, collection versions (Page/HostDOM.swift); nil until used.
    /// Released by `justDOMPageRelease` before the IDL cache (justRealmDestroy / justHeapDestroy / JustRuntime.teardown).
    var page: JustDOMPage?
    /// BRG-12b: the realm's Web Storage document (DOM/Storage.swift); nil until configured or used.
    var storage: JustStorageRealmState?
    var storageManager: JustValue = .undefined
    /// BRG-20: stream cells, iterator prototypes and queuing strategy functions.
    var streams: JustStreamsRealmState?
    var wasm: JustWasmHost?
    /// BRG-14: the realm's WebSocket / EventSource hosts (Net/SocketHosts.swift); nil = the process defaults.
    var sockets: JustSocketRealmState?
    /// DOM-08: focus, checkedness, pending activation / details toggles, the interaction host (DOM/Interaction.swift).
    var interaction: JustDOMInteractionState?
    /// BRG-10b: the realm's fetch settings, in-flight jobs and answer port (DOM/Fetch.swift); nil until used.
    var fetch: JustFetchRealmState?
    /// DOM-23: workers this realm made, its worker scope when it is a worker global (DOM/Workers.swift); nil until used.
    var workers: JustWorkerRealmState?
}

nonisolated func justHostState(_ r: JustRealmPtr) -> JustHostState {
    if let p = r.pointee.host { return Unmanaged<JustHostState>.fromOpaque(p).takeUnretainedValue() }
    let s = JustHostState()
    r.pointee.host = Unmanaged.passRetained(s).toOpaque()
    return s
}

/// The realm's host state if it was ever made (nil: none).
nonisolated func justHostStateIfAny(_ r: JustRealmPtr) -> JustHostState? {
    r.pointee.host.map { Unmanaged<JustHostState>.fromOpaque($0).takeUnretainedValue() }
}

nonisolated func justHostStateDestroy(_ r: JustRealmPtr) {
    guard let p = r.pointee.host else { return }
    r.pointee.host = nil
    let s = Unmanaged<JustHostState>.fromOpaque(p).takeRetainedValue()
    for f in s.functions { f.body = nil; f.ctx = nil }
    s.consoleState = nil
    s.blobURLHost = nil
    s.sockets = nil
    if let f = s.fetch { f.close(); s.fetch = nil }   // BRG-10b: answers after this are refused
    s.eventState = nil
    if let w = s.window { w.release(r.pointee.heap); s.window = nil }
    s.page = nil
    justFree(r.pointee.heap, s.storageManager)
    if let st = s.storage { s.storage = nil; st.release(r.pointee.heap) }   // BRG-12b: cache symbols
    if let streams = s.streams { s.streams = nil; streams.release(r.pointee.heap) }
    if let wasm = s.wasm { s.wasm = nil; wasm.release() }
    if let ml = s.moduleLoader { s.moduleLoader = nil; ml.release(r.pointee.heap) }
    if let m = s.modules { s.modules = nil; m.asyncImport = nil; m.discard(r.pointee.heap); m.loader = nil; m.metaHook = nil }
}

/// The native behind every host function. Args are borrowed in place; the result is owned.
nonisolated let justHostTrampoline: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let index = Int(justData(callee, 0).pointee.int32)
    let state = justHostState(justRealmOf(h, callee))
    guard index < state.functions.count, let ctx = state.functions[index].ctx, let body = state.functions[index].body else {
        return justThrow(h, .error, "host function is no longer available").bits
    }
    let args = UnsafeBufferPointer(start: UnsafeRawPointer(argv).assumingMemoryBound(to: JustValue.self), count: justArgc(argc))
    return body(ctx, JustValue(bits: this), args).bits
}

/// Argument view for host functions: `args[i]` is `undefined` past the end, so ports read like the JS.
/// Borrowed: valid only during the call; `ctx.retain` to keep one.
nonisolated public struct JustArgs: RandomAccessCollection {
    let buffer: UnsafeBufferPointer<JustValue>
    public var startIndex: Int { 0 }
    public var endIndex: Int { buffer.count }
    public subscript(i: Int) -> JustValue { i >= 0 && i < buffer.count ? buffer[i] : .undefined }
}

nonisolated extension JustContext {
    /// Registers `body` as a JS function named `name` on the global object (writable, configurable, not
    /// enumerable, like a builtin). Args are borrowed; the result is owned (return `ctx.retain(arg)` to
    /// hand one back); throw by returning `ctx.throwTypeError(_:)` and friends.
    public func registerNativeFunction(_ name: String, length: Int,
                                       _ body: @escaping (JustContext, JustValue, UnsafeBufferPointer<JustValue>) -> JustValue) {
        defineFunction(on: global, name: name, length: length, body)
    }

    /// Registers `body` as a method `name` of `object` (writable, configurable, not enumerable).
    public func defineFunction(on object: JustValue, name: String, length: Int,
                               _ body: @escaping (JustContext, JustValue, UnsafeBufferPointer<JustValue>) -> JustValue) {
        withRealm {
            let f = makeFunction(name: name, length: length, body)
            guard object.isObj else { release(f); return }
            _ = justDefineValue(h, object.objPtr, justAtom(h, name), f, flags: JP.wc)
        }
    }

    /// `defineFunction` with the `JustArgs` view (`args[0]`, `args.count`, `args.first`).
    public func defineMethod(on object: JustValue, name: String, length: Int,
                             _ body: @escaping (JustContext, JustValue, JustArgs) -> JustValue) {
        defineFunction(on: object, name: name, length: length) { c, this, a in body(c, this, JustArgs(buffer: a)) }
    }

    /// A new, unattached JS function value (owned) that runs `body`.
    public func makeFunction(name: String, length: Int,
                             _ body: @escaping (JustContext, JustValue, UnsafeBufferPointer<JustValue>) -> JustValue) -> JustValue {
        withRealm {
            let state = justHostState(realm)
            let index = state.functions.count
            let fn = JustHostFunction(self, body)
            state.functions.append(fn)
            hostFunctions.append(fn)
            var data = JustValue.int(Int32(index))
            let f = withUnsafePointer(to: &data) {
                justNewNative(h, justHostTrampoline, name: justAtom(h, name), length: length, flags: .hostIndex, data: $0, nData: 1)
            }
            f.objPtr.pointee.flags |= JustObjFlags.lazyNameLength   // its own `name`/`length` (D29), like a builtin
            return f
        }
    }
}

/// Called by the nativeFunction finalize when a host-registered function object (`.hostIndex`, index in data
/// slot 0) is freed: drops its owner entry so the Swift closure and its captures die with the JS function
/// (not at runtime teardown). The slot is left in place (index stability for live functions); its body/ctx are
/// cleared so a stale call throws. `o`'s realm gives the table.
nonisolated func justReleaseHostFunction(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {
    guard let r = h.pointee.realms[Int(o.pointee.realm)], r.pointee.host != nil else { return }
    let state = justHostState(r)
    let index = Int(justDataSlot(o, 0).pointee.int32)
    guard index >= 0, index < state.functions.count else { return }
    state.functions[index].body = nil
    state.functions[index].ctx = nil
}
