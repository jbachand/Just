// Proxy.swift — BLT-08: the Proxy constructor, Proxy.revocable, ProxyCreate, IsArray through proxies, the JSC texts of
// every proxy error, and the plumbing every trap shares (written from ES 10.5 / 28.2 over CORE-05's proxy payload).
//
//   * A proxy is class `.proxy` (exotic, CORE-05 record: target + handler, both owned, null once revoked). Callability
//     is per instance (`b` bits isFunc / isConstructor, fixed at ProxyCreate from the target): justIsCallable /
//     justIsConstructor (Call.swift) read them.
//   * The internal methods live in ProxyTraps.swift (get/set/has/delete/getOwnProperty/defineOwnProperty) and
//     ProxyTrapsMore.swift (ownKeys, prototype, extensibility, [[Call]], [[Construct]], the class row).
//   * Every op opens the proxy with `justProxyOpen`: revoked check, the target and handler DUPPED (a trap may revoke
//     the proxy while it runs), the trap looked up with GetMethod semantics. `JustProxyOpen.close` releases them.
//   * Texts are JSC's (Scripts/just_jsc_probes.js rows `rt.proxy.*` / `tmpl.proxy.*`; ProxyReflectTests diffs every
//     row of `justProxyTextRows` against the capture). Kept in this file, not JustMsg: most are templates.
//   * Deviation from jsc kept on purpose (spec, test262): a revoked proxy is accepted as target / handler of
//     `new Proxy` (ES2020 dropped the check; jsc still throws the revoked text).

import Foundation

// MARK: - Texts (JSC, captured)

nonisolated enum JustProxyText {
    static let revoked = "Proxy has already been revoked. No more operations are allowed to be performed on it"
    static let getNonWritable = "Proxy handler's 'get' result of a non-configurable and non-writable property should be the same value as the target's property"
    static let getNoGetter = "Proxy handler's 'get' result of a non-configurable accessor property without a getter should be undefined"
    static let setNonWritable = "Proxy handler's 'set' on a non-configurable and non-writable property on 'target' should either return false or be the same value already on the 'target'"
    static let setNoSetter = "Proxy handler's 'set' method on a non-configurable accessor property without a setter should return false"
    static let hasNonConfig = "Proxy 'has' must return 'true' for non-configurable properties"
    static let hasNonExt = "Proxy 'has' must return 'true' for a non-extensible 'target' object with a configurable property"
    static let deleteNonConfig = "Proxy handler's 'deleteProperty' method should return false when the target's property is not configurable"
    static let deleteNonExt = "Proxy handler's 'deleteProperty' method should return false when the target has property and is not extensible"
    static let gopdBadResult = "result of 'getOwnPropertyDescriptor' call should either be an Object or undefined"
    static let gopdUndefNonConfig = "When the result of 'getOwnPropertyDescriptor' is undefined the target must be configurable"
    static let gopdUndefNonExt = "When 'getOwnPropertyDescriptor' returns undefined, the 'target' of a Proxy should be extensible"
    static let gopdIncompatible = "Result from 'getOwnPropertyDescriptor' fails the IsCompatiblePropertyDescriptor test"
    static let gopdNonConfig = "Result from 'getOwnPropertyDescriptor' can't be non-configurable when the 'target' doesn't have it as an own property or if it is a configurable own property on 'target'"
    static let gopdNonWritable = "Result from 'getOwnPropertyDescriptor' can't be non-configurable and non-writable when the target's property is writable"
    static let defNonExt = "Proxy's 'defineProperty' trap returned true even though getOwnPropertyDescriptor of the Proxy's target returned undefined and the target is non-extensible"
    static let defNonConfigMissing = "Proxy's 'defineProperty' trap returned true for a non-configurable field even though getOwnPropertyDescriptor of the Proxy's target returned undefined"
    static let defIncompatible = "Proxy's 'defineProperty' trap did not define a property on its target that is compatible with the trap's input descriptor"
    static let defNonConfigTargetConfig = "Proxy's 'defineProperty' trap did not define a non-configurable property on its target even though the input descriptor to the trap said it must do so"
    static let defNonWritable = "Proxy's 'defineProperty' trap returned true for a non-writable input descriptor when the target's property is non-configurable and writable"
    static let ownKeysNotObject = "Proxy handler's 'ownKeys' method must return an object"
    static let ownKeysBadElement = "Proxy handler's 'ownKeys' method must return an array-like object containing only Strings and Symbols"
    static let ownKeysDuplicate = "Proxy handler's 'ownKeys' trap result must not contain any duplicate names"
    static let ownKeysExtra = "Proxy handler's 'ownKeys' method returned a key that was not present in its non-extensible target"
    static let gpoBadResult = "Proxy handler's 'getPrototypeOf' trap should either return an object or null"
    static let gpoNonExt = "Proxy's 'getPrototypeOf' trap for a non-extensible target should return the same value as the target's prototype"
    static let spoFalse = "Proxy 'setPrototypeOf' returned false indicating it could not set the prototype value. The operation was expected to succeed"
    static let spoNonExt = "Proxy 'setPrototypeOf' trap returned true when its target is non-extensible and the new prototype value is not the same as the current prototype value. It should have returned false"
    static let isExtFalse = "Proxy object's 'isExtensible' trap returned false when the target is extensible. It should have returned true"
    static let isExtTrue = "Proxy object's 'isExtensible' trap returned true when the target is non-extensible. It should have returned false"
    static let prevExtTrue = "Proxy's 'preventExtensions' trap returned true even though its target is extensible. It should have returned false"
    static let constructNotObject = "Result from Proxy handler's 'construct' method should be an object"

    static func trapNotCallable(_ trap: String) -> String { "'\(trap)' property of a Proxy's handler should be callable" }
    static func setFalsy(_ key: String) -> String { "Proxy object's 'set' trap returned falsy value for property '\(key)'" }
    static func defineFalsy(_ key: String) -> String { "Proxy's 'defineProperty' trap returned falsy value for property '\(key)'" }
    static func ownKeysMissingNonConfig(_ key: String) -> String {
        "Proxy object's 'target' has the non-configurable property '\(key)' that was not in the result from the 'ownKeys' trap"
    }
    static func ownKeysMissingConfig(_ key: String) -> String {
        "Proxy object's non-extensible 'target' has configurable property '\(key)' that was not in the result from the 'ownKeys' trap"
    }
}

/// (probe id, text) for every static text above; ProxyReflectTests diffs them against Tests/JustTests/JscCapturedTexts.swift.
nonisolated let justProxyTextRows: [(String, String)] = [
    ("rt.proxy.revoked", JustProxyText.revoked), ("rt.proxy.getNonWritable", JustProxyText.getNonWritable),
    ("rt.proxy.getNoGetter", JustProxyText.getNoGetter), ("rt.proxy.setNonWritable", JustProxyText.setNonWritable),
    ("rt.proxy.setNoSetter", JustProxyText.setNoSetter), ("rt.proxy.hasNonConfig", JustProxyText.hasNonConfig),
    ("rt.proxy.hasNonExt", JustProxyText.hasNonExt), ("rt.proxy.deleteNonConfig", JustProxyText.deleteNonConfig),
    ("rt.proxy.deleteNonExt", JustProxyText.deleteNonExt), ("rt.proxy.gopdBadResult", JustProxyText.gopdBadResult),
    ("rt.proxy.gopdUndefNonConfig", JustProxyText.gopdUndefNonConfig), ("rt.proxy.gopdUndefNonExt", JustProxyText.gopdUndefNonExt),
    ("rt.proxy.gopdIncompatible", JustProxyText.gopdIncompatible), ("rt.proxy.gopdNonConfig", JustProxyText.gopdNonConfig),
    ("rt.proxy.gopdNonWritable", JustProxyText.gopdNonWritable), ("rt.proxy.defNonExt", JustProxyText.defNonExt),
    ("rt.proxy.defNonConfigMissing", JustProxyText.defNonConfigMissing), ("rt.proxy.defIncompatible", JustProxyText.defIncompatible),
    ("rt.proxy.defNonConfigTargetConfig", JustProxyText.defNonConfigTargetConfig), ("rt.proxy.defNonWritable", JustProxyText.defNonWritable),
    ("rt.proxy.ownKeysNotObject", JustProxyText.ownKeysNotObject), ("rt.proxy.ownKeysBadElement", JustProxyText.ownKeysBadElement),
    ("rt.proxy.ownKeysDuplicate", JustProxyText.ownKeysDuplicate), ("rt.proxy.ownKeysExtra", JustProxyText.ownKeysExtra),
    ("rt.proxy.gpoBadResult", JustProxyText.gpoBadResult), ("rt.proxy.gpoNonExt", JustProxyText.gpoNonExt),
    ("rt.proxy.spoFalse", JustProxyText.spoFalse), ("rt.proxy.spoNonExt", JustProxyText.spoNonExt),
    ("rt.proxy.isExtFalse", JustProxyText.isExtFalse), ("rt.proxy.isExtTrue", JustProxyText.isExtTrue),
    ("rt.proxy.prevExtTrue", JustProxyText.prevExtTrue), ("rt.proxy.constructNotObject", JustProxyText.constructNotObject),
]

/// The text ObjectOps' justSetPrototypeOf throws when a proxy's [[SetPrototypeOf]] answers false under throwOnFail.
nonisolated let justProxySetProtoFalseText: String = JustProxyText.spoFalse

/// A key as JSC prints it in proxy texts: the string, a symbol's description.
nonisolated func justProxyKeyName(_ h: JustHeapPtr, _ a: JustAtom) -> String { justAtomToSwiftString(h, a) }

@inline(never) nonisolated func justProxyThrow(_ h: JustHeapPtr, _ text: String) -> Int32 {
    _ = justThrow(h, .typeError, text)
    return -1
}

// MARK: - Opening a proxy for one internal method

/// The state of one internal-method call: target and handler OWNED (dupped), the trap owned (`.undefined` = absent).
nonisolated struct JustProxyOpen {
    var target: JustValue
    var handler: JustValue
    var trap: JustValue
    @inline(__always) var targetObj: UnsafeMutablePointer<JustObject> { target.objPtr }
    @inline(__always) var hasTrap: Bool { !trap.isUndefined }
    @inline(__always) func close(_ h: JustHeapPtr) { justFree(h, trap); justFree(h, handler); justFree(h, target) }
}

/// Steps 1-6 of every proxy internal method: revoked → TypeError; trap = GetMethod(handler, name) (non-callable →
/// JSC's "'name' property of a Proxy's handler should be callable"). nil = exception thrown.
nonisolated func justProxyOpen(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ trapName: JustAtom) -> JustProxyOpen? {
    if justProxyRevoked(o) { _ = justThrow(h, .typeError, JustProxyText.revoked); return nil }
    let r = justProxyRecord(o)
    let target = justDupped(r.pointee.target), handler = justDupped(r.pointee.handler)
    // PERF-PROXY: the trap is an own data property of a plain handler object (class Object, nothing lazy) holding a
    // function: GetMethod on it runs no JS and finds exactly this slot. Anything else (absent, inherited, accessor,
    // exotic or lazy handler, a non-function value) takes the generic lookup below.
    let ho = handler.objPtr
    let lazy = JustObjFlags.lazyPrototype | JustObjFlags.lazyNameLength | JustObjFlags.membersPending
    if ho.pointee.classID == JustClass.object.rawValue, ho.pointee.flags & lazy == 0 {
        let s = ho.pointee.shape
        if s.pointee.flags & JustShapeFlags.hasLazy == 0 {
            let i = justShapeFind(s, trapName)
            if i >= 0, UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindData {
                let t = justSlot(ho, Int(i)).pointee
                if t.isObj {
                    let cid = t.objPtr.pointee.classID
                    if cid == JustClass.bytecodeFunction.rawValue || cid == JustClass.nativeFunction.rawValue {
                        return JustProxyOpen(target: target, handler: handler, trap: justDupped(t))
                    }
                }
            }
        }
    }
    let trap = justGet(h, handler.objPtr, trapName)
    if trap.isException { justFree(h, handler); justFree(h, target); return nil }
    if trap.isUndefinedOrNull { return JustProxyOpen(target: target, handler: handler, trap: .undefined) }
    if !justIsCallable(h, trap) {
        justFree(h, trap); justFree(h, handler); justFree(h, target)
        _ = justThrow(h, .typeError, JustProxyText.trapNotCallable(justAtomToSwiftString(h, trapName)))
        return nil
    }
    return JustProxyOpen(target: target, handler: handler, trap: trap)
}

/// Call(trap, handler, args) with 1-4 borrowed arguments; owned result.
nonisolated func justProxyCallTrap(_ h: JustHeapPtr, _ p: JustProxyOpen, _ a0: JustValue, _ a1: JustValue = .undefined,
                                   _ a2: JustValue = .undefined, _ a3: JustValue = .undefined, n: Int) -> JustValue {
    var a = (a0, a1, a2, a3)
    // PERF-PROXY: a bytecode trap of the current realm enters its frame directly (what justCall does for it, without
    // the class dispatch and the realm switch test's closure).
    let t = p.trap.objPtr
    if t.pointee.classID == JustClass.bytecodeFunction.rawValue, t.pointee.realm == h.pointee.realmIndex {
        return withUnsafeBytes(of: &a) {
            justCallBytecode(h, t, p.handler, $0.baseAddress!.assumingMemoryBound(to: JustValue.self), n, construct: false)
        }
    }
    return withUnsafeBytes(of: &a) { justCall(h, p.trap, p.handler, $0.baseAddress!.assumingMemoryBound(to: JustValue.self), n) }
}

/// ToBoolean of a trap result (consumed); nil = the trap threw.
@inline(__always) nonisolated func justProxyBool(_ h: JustHeapPtr, _ r: JustValue) -> Bool? {
    if r.isException { return nil }
    let b = justToBoolean(r)
    justFree(h, r)
    return b
}

// MARK: - ProxyCreate, the constructor, Proxy.revocable

/// ProxyCreate (ES 10.5.14): `target` / `handler` borrowed; owned proxy or .exception.
nonisolated func justProxyCreate(_ h: JustHeapPtr, _ target: JustValue, _ handler: JustValue) -> JustValue {
    guard target.isObj else { return justThrow(h, .typeError, .proxyTargetNotObject) }
    guard handler.isObj else { return justThrow(h, .typeError, .proxyHandlerNotObject) }
    return justNewProxyObject(h, target: target, handler: handler,
                              isFunc: justIsCallable(h, target), isConstructor: justIsConstructor(h, target))
}

nonisolated let justProxyCtor: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard justIsConstruct(argc) else { return justThrowRequiresNew(h, "Proxy").bits }
    return justProxyCreate(h, justArg(argv, argc, 0), justArg(argv, argc, 1)).bits
}

/// The revoke function of Proxy.revocable: data slot 0 = the proxy (owned) until the first call.
nonisolated let justProxyRevokeFn: JustNativeFn = { hp, _, _, _, callee in
    let h = justHeap(hp)
    let slot = justData(callee, 0)
    let p = slot.pointee
    if p.isObj {
        slot.pointee = .undefined
        justProxyRevoke(h, p.objPtr)
        justFree(h, p)
    }
    return JustValue.undefined.bits
}

nonisolated let justProxyRevocable: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let p = justProxyCreate(h, justArg(argv, argc, 0), justArg(argv, argc, 1))
    if p.isException { return p.bits }
    var data = justDupped(p)
    let revoke = withUnsafePointer(to: &data) { justNewNative(h, justProxyRevokeFn, name: JA.emptyString, length: 0, data: $0, nData: 1) }
    revoke.objPtr.pointee.flags |= JustObjFlags.lazyNameLength
    let result = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
    _ = justDefineValue(h, result, JA.proxy, p, flags: JP.cwe)
    _ = justDefineValue(h, result, JA.revoke, revoke, flags: JP.cwe)
    return JustValue.obj(result).bits
}

nonisolated let justProxyFamily = JustFamily(
    protoSlot: nil, ctorSlot: .proxyCtor, protoProto: nil, ctorProto: .functionProto, instanceClass: nil,
    ctor: (name: "Proxy", len: 2, fn: justProxyCtor, flags: [.constructor]), globalName: .name("Proxy"),
    statics: [.method(.name("revocable"), len: 2, justProxyRevocable)],
    protoMembers: [], species: false)

// MARK: - IsArray

/// IsArray (ES 7.2.2) of a proxy: follows [[ProxyTarget]]; a revoked proxy throws JSC's generic revoked text (callers
/// with their own wording, Array.isArray / Object.prototype.toString, check `justProxyRevoked` first). 1 / 0 / -1.
nonisolated func justProxyIsArray(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Int32 {
    var cur = o
    var depth = 0
    while cur.pointee.classID == JustClass.proxy.rawValue {
        if justProxyRevoked(cur) { _ = justThrow(h, .typeError, JustProxyText.revoked); return -1 }
        cur = justProxyRecord(cur).pointee.target.objPtr
        depth &+= 1
        if depth > 1_000_000 { _ = justThrow(h, .rangeError, .stackOverflow); return -1 }
    }
    return cur.pointee.classID == JustClass.array.rawValue ? 1 : 0
}
