// Reflect.swift — BLT-08: the Reflect namespace (ES 28.1), one native per method over the internal-method entry
// points (Props / ObjectOps / Call), so proxies and every other exotic class are reached through the class table.
// Texts are JSC's ("Reflect.<m> requires the first argument be an object" and friends, probes `rt.reflect.*`).
// `justCreateListFromArrayLike` (ES 7.3.18) lives here; past `justMaxApplyArgs` elements it throws JSC's
// RangeError "Maximum call stack size exceeded." (jsc's limit is stack-dependent, ~638k on this Mac).

import Foundation

nonisolated enum JustReflectText {
    static func firstNotObject(_ m: String) -> String { "Reflect.\(m) requires the first argument be an object" }
    static let applyNotCallable = "Reflect.apply requires the first argument be a function"
    static let applyArgs = "Reflect.apply requires the third argument be an object"
    static let constructNotCtor = "Reflect.construct requires the first argument be a constructor"
    static let constructNewTarget = "Reflect.construct requires the third argument be a constructor if present"
    static let constructArgs = "Reflect.construct requires the second argument be an object"
    static let setProtoProto = "Reflect.setPrototypeOf requires the second argument be either an object or null"
}

/// (probe id, text) rows diffed against the capture by ProxyReflectTests.
nonisolated let justReflectTextRows: [(String, String)] = [
    ("rt.reflect.applyNotCallable", JustReflectText.applyNotCallable), ("rt.reflect.applyArgs", JustReflectText.applyArgs),
    ("rt.reflect.constructNotCtor", JustReflectText.constructNotCtor), ("rt.reflect.constructNewTarget", JustReflectText.constructNewTarget),
    ("rt.reflect.constructArgs", JustReflectText.constructArgs), ("rt.reflect.setProtoProto", JustReflectText.setProtoProto),
    ("rt.reflect.get", JustReflectText.firstNotObject("get")), ("rt.reflect.ownKeys", JustReflectText.firstNotObject("ownKeys")),
]

nonisolated let justMaxApplyArgs: Int64 = 600_000

/// CreateListFromArrayLike (ES 7.3.18, no element-type restriction): `v` borrowed; values appended owned. `notObject`
/// is the caller's TypeError text. false = exception.
nonisolated func justCreateListFromArrayLike(_ h: JustHeapPtr, _ v: JustValue, notObject: String, _ out: inout JustValueList) -> Bool {
    guard v.isObj else { _ = justThrow(h, .typeError, notObject); return false }
    let o = v.objPtr
    let lv = justGet(h, o, JA.length)
    if lv.isException { return false }
    guard let len = justToLength(h, lv) else { justFree(h, lv); return false }
    justFree(h, lv)
    if len > justMaxApplyArgs { _ = justThrow(h, .rangeError, .stackOverflow); return false }
    var i: UInt32 = 0
    while Int64(i) < len {
        let e = justGetIndex(h, o, i)
        if e.isException { return false }
        justListAppend(h, &out, e)
        i &+= 1
    }
    return true
}

/// The first argument as an object, or JSC's "Reflect.<m> requires the first argument be an object".
@inline(__always) nonisolated private func justReflectTarget(_ h: JustHeapPtr, _ argv: UnsafeMutableRawPointer, _ argc: Int32,
                                                            _ m: StaticString) -> UnsafeMutablePointer<JustObject>? {
    let t = justArg(argv, argc, 0)
    if t.isObj { return t.objPtr }
    _ = justThrow(h, .typeError, JustReflectText.firstNotObject(m.description))
    return nil
}

/// ToPropertyKey of argument `i`; nil = exception.
@inline(__always) nonisolated private func justReflectKey(_ h: JustHeapPtr, _ argv: UnsafeMutableRawPointer, _ argc: Int32, _ i: Int) -> JustAtom? {
    let a = justToPropertyKey(h, justArg(argv, argc, i))
    if a == JA.null && justHasException(h) { return nil }
    return a
}

@inline(__always) nonisolated private func justBoolResult(_ r: Int32) -> UInt64 {
    r < 0 ? JustValue.exception.bits : JustValue.bool(r == 1).bits
}

nonisolated let justReflectApply: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let f = justArg(argv, argc, 0)
    if !justIsCallable(h, f) { return justThrow(h, .typeError, JustReflectText.applyNotCallable).bits }
    var list = JustValueList(ptr: nil, count: 0, cap: 0)
    defer { justListFree(h, &list) }
    guard justCreateListFromArrayLike(h, justArg(argv, argc, 2), notObject: JustReflectText.applyArgs, &list) else { return justExc }
    return justCall(h, f, justArg(argv, argc, 1), list.ptr.map { UnsafePointer($0) }, list.count).bits
}

nonisolated let justReflectConstruct: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let f = justArg(argv, argc, 0)
    if !justIsConstructor(h, f) { return justThrow(h, .typeError, JustReflectText.constructNotCtor).bits }
    let nt = justArgc(argc) > 2 ? justArg(argv, argc, 2) : f
    if !justIsConstructor(h, nt) { return justThrow(h, .typeError, JustReflectText.constructNewTarget).bits }
    var list = JustValueList(ptr: nil, count: 0, cap: 0)
    defer { justListFree(h, &list) }
    guard justCreateListFromArrayLike(h, justArg(argv, argc, 1), notObject: JustReflectText.constructArgs, &list) else { return justExc }
    return justConstruct(h, f, newTarget: nt, list.ptr.map { UnsafePointer($0) }, list.count).bits
}

nonisolated let justReflectDefineProperty: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justReflectTarget(h, argv, argc, "defineProperty"), let a = justReflectKey(h, argv, argc, 1) else { return justExc }
    var d = JustPropDesc()
    guard justToPropDesc(h, justArg(argv, argc, 2), &d) else { return justExc }
    let r = justDefine(h, o, a, &d, flags: 0)
    justFreePropDesc(h, &d)
    return justBoolResult(r)
}

nonisolated let justReflectDeleteProperty: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justReflectTarget(h, argv, argc, "deleteProperty"), let a = justReflectKey(h, argv, argc, 1) else { return justExc }
    return justBoolResult(justDelete(h, o, a, flags: 0))
}

nonisolated let justReflectGet: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justReflectTarget(h, argv, argc, "get"), let a = justReflectKey(h, argv, argc, 1) else { return justExc }
    let recv = justArgc(argc) > 2 ? justArg(argv, argc, 2) : JustValue.obj(o)
    return justGetWithReceiver(h, o, a, receiver: recv).bits
}

nonisolated let justReflectGetOwnPropertyDescriptor: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justReflectTarget(h, argv, argc, "getOwnPropertyDescriptor"), let a = justReflectKey(h, argv, argc, 1) else { return justExc }
    var d = JustPropDesc()
    let r = justGetOwn(h, o, a, &d)
    if r < 0 { return justExc }
    if r == 0 { return JustValue.undefined.bits }
    let v = justFromPropDesc(h, &d)
    justFreePropDesc(h, &d)
    return v.bits
}

nonisolated let justReflectGetPrototypeOf: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justReflectTarget(h, argv, argc, "getPrototypeOf") else { return justExc }
    return justGetPrototypeOf(h, o).bits
}

nonisolated let justReflectHas: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justReflectTarget(h, argv, argc, "has"), let a = justReflectKey(h, argv, argc, 1) else { return justExc }
    return justBoolResult(justHas(h, o, a))
}

nonisolated let justReflectIsExtensible: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justReflectTarget(h, argv, argc, "isExtensible") else { return justExc }
    return justBoolResult(justIsExtensible(h, o))
}

nonisolated let justReflectOwnKeys: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justReflectTarget(h, argv, argc, "ownKeys") else { return justExc }
    var list = JustValueList(ptr: nil, count: 0, cap: 0)
    guard justOwnKeys(h, o, [.strings, .symbols], &list) else { justListFree(h, &list); return justExc }
    guard let p = list.ptr else { return justNewArray(h, capacity: 0).bits }
    let arr = justNewArrayFrom(h, p, list.count, consume: true)
    p.deallocate()
    return arr.bits
}

nonisolated let justReflectPreventExtensions: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justReflectTarget(h, argv, argc, "preventExtensions") else { return justExc }
    return justBoolResult(justPreventExtensions(h, o))
}

nonisolated let justReflectSet: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justReflectTarget(h, argv, argc, "set"), let a = justReflectKey(h, argv, argc, 1) else { return justExc }
    let recv = justArgc(argc) > 3 ? justArg(argv, argc, 3) : JustValue.obj(o)
    return justBoolResult(justSetWithReceiver(h, o, a, justDupped(justArg(argv, argc, 2)), receiver: recv, flags: 0))
}

nonisolated let justReflectSetPrototypeOf: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    guard let o = justReflectTarget(h, argv, argc, "setPrototypeOf") else { return justExc }
    let proto = justArg(argv, argc, 1)
    if !proto.isObj && !proto.isNull { return justThrow(h, .typeError, JustReflectText.setProtoProto).bits }
    return justBoolResult(justSetPrototypeOf(h, o, proto, throwOnFail: false))
}

nonisolated let justReflectFamily = JustFamily(
    protoSlot: nil, ctorSlot: .reflectObject, protoProto: nil, ctorProto: .objectProto, instanceClass: nil,
    ctor: nil, globalName: .name("Reflect"),
    statics: [
        .method(.name("apply"), len: 3, justReflectApply),
        .method(.name("construct"), len: 2, justReflectConstruct),
        .method(.name("defineProperty"), len: 3, justReflectDefineProperty),
        .method(.name("deleteProperty"), len: 2, justReflectDeleteProperty),
        .method(.name("get"), len: 2, justReflectGet),
        .method(.name("getOwnPropertyDescriptor"), len: 2, justReflectGetOwnPropertyDescriptor),
        .method(.name("getPrototypeOf"), len: 1, justReflectGetPrototypeOf),
        .method(.name("has"), len: 2, justReflectHas),
        .method(.name("isExtensible"), len: 1, justReflectIsExtensible),
        .method(.name("ownKeys"), len: 1, justReflectOwnKeys),
        .method(.name("preventExtensions"), len: 1, justReflectPreventExtensions),
        .method(.name("set"), len: 3, justReflectSet),
        .method(.name("setPrototypeOf"), len: 2, justReflectSetPrototypeOf),
        .tag("Reflect"),
    ],
    protoMembers: [], species: false)
