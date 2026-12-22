// Bindings/RuntimeInstall.swift — DOM-14: lazy interface prototype objects and interface objects (§9c rule 2, D89),
// wrapper creation (D84: `a` = payload, `b` = mark | id), [LegacyUnforgeable] instance members, and the host classes
// behind them (prototypes are a reify-only exotic class; wrappers with named/indexed properties get the CORE-24 hooks).
//
// Laziness: nothing exists until asked for. `justIDLPrototype(id)` makes an EMPTY prototype object flagged
// `membersPending`; the engine calls the class `reify` before any own-key observation of it (Props/ObjectOps/IC), and
// reify defines every row at once in table order (one shape chain). `justIDLInterfaceObject(id)` makes the interface
// object with its statics (statics are few; they are defined eagerly). DOM-15 drives these from lazy globals.

import Foundation

// MARK: - Classes

nonisolated func justIDLRegisterClasses(_ h: JustHeapPtr, _ c: UnsafeMutablePointer<JustIDLRealmCache>) {
    // Prototype objects: reify only (ICs may cache them once reified; every other op is ordinary).
    let ex = UnsafeMutablePointer(mutating: justMakeHostExotic(h, JustHostPropertyHooks()))
    ex.pointee = JustExoticOps()
    ex.pointee.reify = justIDLReifyOp
    var p = JustClassInfo()
    p.name = justStaticAtom(h, "IDLPrototype"); p.flags = [.host]; p.exotic = UnsafePointer(ex)
    c.pointee.protoClass = justRegisterHostClass(h, p)
    // Default wrapper class: the payload word is not owned by the wrapper.
    var w = JustClassInfo()
    w.name = justStaticAtom(h, "IDLWrapper"); w.flags = [.host]
    c.pointee.plainClass = justRegisterHostClass(h, w)
    // Pair iterators: a record owning the iterated object.
    var it = JustClassInfo()
    it.name = justStaticAtom(h, "IDLPairIterator"); it.flags = [.host, .hasPayload]
    it.finalize = justIDLIterFinalize; it.trace = justIDLIterTrace
    c.pointee.iterClass = justRegisterHostClass(h, it)
}

/// Registers the wrapper class of interface `id` (once per realm; later calls return the same id): `finalize`/`trace`
/// own the payload (D96), the row's named/indexed hooks (D88) become the class's exotic ops, `flags` adds e.g.
/// `.isHTMLDDA` / `.keepsWrapperAlive`. Interfaces without a registered class use the plain wrapper class.
nonisolated func justIDLWrapperClass(_ h: JustHeapPtr, _ id: Int, finalize: JustFinalizeFn? = nil, trace: JustTraceFn? = nil,
                                     flags: JustClassFlags = []) -> UInt16 {
    let c = justIDLCacheOrDie(h)
    if c.pointee.wrapperClass[id] != 0 { return c.pointee.wrapperClass[id] }
    let row = justIDLInterfaceRow(c, id)
    var info = JustClassInfo()
    info.name = justStaticAtom(h, row.pointee.name)
    info.flags = flags.union(.host)
    if finalize != nil || trace != nil { info.flags.insert(.hasPayload) }
    info.finalize = finalize; info.trace = trace
    if let hk = row.pointee.hooks { info.exotic = justMakeHostExotic(h, hk) }
    let cls = justRegisterHostClass(h, info)
    c.pointee.wrapperClass[id] = cls
    return cls
}

// MARK: - Prototype objects

/// The cache of the realm that created `o` (reify can run while another realm is current).
@inline(__always) nonisolated func justIDLCacheOf(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustIDLRealmCache>? {
    h.pointee.realms[Int(o.pointee.realm)]?.pointee.idl?.assumingMemoryBound(to: JustIDLRealmCache.self)
}

/// The interface prototype object of `id` in the current realm (borrowed; made on first use, members pending).
nonisolated func justIDLPrototype(_ h: JustHeapPtr, _ id: Int) -> UnsafeMutablePointer<JustObject> {
    let c = justIDLCacheOrDie(h)
    let cached = c.pointee.protos[id]
    if cached.isObj { return cached.objPtr }
    let row = justIDLInterfaceRow(c, id)
    let parent = row.pointee.parent >= 0 ? justIDLPrototype(h, Int(row.pointee.parent))
        : justIntrinsicObject(h, row.pointee.flags & JustIDLFlags.errorPrototype != 0 ? .errorProto : .objectProto)
    let o = justNewHostObject(h, class: c.pointee.protoClass, proto: parent, payload: nil,
                              word: justIDLProtoMark | UInt64(id)).objPtr
    if !row.pointee.proto.isEmpty { o.pointee.flags |= JustObjFlags.membersPending }
    c.pointee.protos[id] = .obj(o)
    return o
}

nonisolated private let justIDLReifyOp: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32 = { hp, op in
    let h = justHeap(hp), o = op.assumingMemoryBound(to: JustObject.self)
    if o.pointee.flags & JustObjFlags.membersPending == 0 { return 1 }
    o.pointee.flags &= ~JustObjFlags.membersPending
    guard let c = justIDLCacheOf(h, o) else { return 1 }
    let id = Int(UInt16(truncatingIfNeeded: o.pointee.b))
    let saved = h.pointee.realm
    let realm = h.pointee.realms[Int(o.pointee.realm)].unsafelyUnwrapped
    if realm != saved { justEnterRealm(h, realm) }
    justIDLDropMemberSet(c, id)                        // DOM-15: the chain-walk filter is not needed once reified
    justIDLDefineRows(h, c, o, justIDLInterfaceRow(c, id).pointee.proto)
    if realm != saved { justEnterRealm(h, saved) }
    return 1
}

/// Defines `rows` on `o` in order; special rows take the realm's values.
nonisolated func justIDLDefineRows(_ h: JustHeapPtr, _ c: UnsafeMutablePointer<JustIDLRealmCache>, _ o: UnsafeMutablePointer<JustObject>,
                                   _ rows: [JustMember]) {
    let sink = JustMemberSink(target: o, defs: nil)
    for m in rows {
        if case .method(let k, _, let fn, let magic, let attrs) = m, justIDLIsSpecial(fn) {
            let a = justKeyAtom(h, k)
            var v = JustValue.undefined
            switch magic {
            case JustIDLSpecial.interfaceObject:
                let id = Int(UInt16(truncatingIfNeeded: o.pointee.b))
                v = justDupped(justIDLInterfaceObject(h, id))
            case JustIDLSpecial.ownEntries, JustIDLSpecial.ownValues:
                var d = JustPropDesc()
                if justGetOwn(h, o, magic == JustIDLSpecial.ownEntries ? JA.entries : JA.values, &d) > 0 {
                    v = d.value; d.value = .undefined; justFreePropDesc(h, &d)
                }
            default:
                let names: [JustAtom] = [JA.entries, JA.keys, JA.values, JA.forEach]
                let i = Int(magic) - Int(JustIDLSpecial.arrayEntries)
                if i >= 0 && i < names.count, let ap = justIntrinsicObject(h, .arrayProto) {
                    v = justGet(h, ap, names[i])
                    if v.isException { _ = justTakeException(h); v = .undefined }
                }
            }
            if v.isUndefined { continue }             // %Array.prototype.x% not installed yet (BLT-03)
            _ = justDefineValue(h, o, a, v, flags: UInt32(attrs.rawValue))
            continue
        }
        justDefineMember(h, sink, m)
    }
}

// MARK: - Interface objects

nonisolated private let justIDLIllegalCtor: JustNativeFn = { hp, _, _, _, _ in
    justIDLThrowIllegalConstructor(justHeap(hp))
}

/// The interface object (or namespace object) of `id` in the current realm (borrowed; made on first use).
nonisolated func justIDLInterfaceObject(_ h: JustHeapPtr, _ id: Int) -> JustValue {
    let c = justIDLCacheOrDie(h)
    if c.pointee.ctors[id].isObj { return c.pointee.ctors[id] }
    let row = justIDLInterfaceRow(c, id)
    let nameAtom = justStaticAtom(h, row.pointee.name)
    let o: UnsafeMutablePointer<JustObject>
    if row.pointee.flags & JustIDLFlags.namespace != 0 {
        var proto = justIntrinsicObject(h, .objectProto)
        var made: UnsafeMutablePointer<JustObject>? = nil
        if row.pointee.flags & JustIDLFlags.namespacePrototypeObject != 0 {   // BRG-03: WebKit's console
            made = justNewObject(h, proto: proto); proto = made
        }
        o = justNewObject(h, proto: proto)
        if let made { justFree(h, .obj(made)) }       // the namespace object's shape holds its prototype
        c.pointee.ctors[id] = .obj(o)
    } else {
        let fv = justNewNative(h, row.pointee.ctor ?? justIDLIllegalCtor, name: nameAtom, length: Int(row.pointee.ctorLength),
                               flags: [.constructor])
        o = fv.objPtr
        if row.pointee.parent >= 0 {
            let pc = justIDLInterfaceObject(h, Int(row.pointee.parent))
            justSetInitialProto(h, o, pc.objPtr)
        }
        c.pointee.ctors[id] = fv                       // before `prototype`: reify of the prototype reads it back
        _ = justDefineValue(h, o, JA.length, .int(Int32(row.pointee.ctorLength)), flags: JP.configurable)
        _ = justDefineValue(h, o, JA.name, justNewString(h, row.pointee.name.description), flags: JP.configurable)
        if row.pointee.flags & JustIDLFlags.callbackInterface == 0 {
            let p = justIDLPrototype(h, id)
            _ = justDefineValue(h, o, JA.prototype, justDupped(.obj(p)), flags: 0)
        }
    }
    justIDLDefineRows(h, c, o, row.pointee.statics)
    return c.pointee.ctors[id]
}

/// Defines the interface object of `id` (and its [LegacyWindowAlias] names) on the current global as {W, C}.
/// Eager form (`justIDLInstall(..., eager: true)`); DOM-15's lazy globals (Runtime/LazyGlobal.swift) reserve the same
/// keys as kind-lazy entries and make the same values on first touch.
nonisolated func justIDLDefineGlobal(_ h: JustHeapPtr, _ id: Int) {
    let c = justIDLCacheOrDie(h)
    let row = justIDLInterfaceRow(c, id)
    if row.pointee.flags & JustIDLFlags.noInterfaceObject != 0 { return }
    let g = h.pointee.realm.pointee.global
    let v = justIDLInterfaceObject(h, id)
    _ = justDefineValue(h, g, justStaticAtom(h, row.pointee.name), justDupped(v), flags: JP.wc)
    for a in row.pointee.aliases { _ = justDefineValue(h, g, justStaticAtom(h, a), justDupped(v), flags: JP.wc) }
    for (k, f) in row.pointee.factories.enumerated() {
        _ = justDefineValue(h, g, justStaticAtom(h, f.name), justIDLNewFactory(h, id, k), flags: JP.wc)
    }
}

/// [LegacyFactoryFunction] `k` of interface `id` (owned): a constructor whose `prototype` is the interface prototype.
/// Shared by the eager global above and DOM-15's lazy global materialisation.
nonisolated func justIDLNewFactory(_ h: JustHeapPtr, _ id: Int, _ k: Int) -> JustValue {
    let f = justIDLInterfaceRow(justIDLCacheOrDie(h), id).pointee.factories[k]
    let fv = justNewNative(h, f.fn, name: justStaticAtom(h, f.name), length: Int(f.len), flags: [.constructor])
    _ = justDefineValue(h, fv.objPtr, JA.length, .int(Int32(f.len)), flags: JP.configurable)
    _ = justDefineValue(h, fv.objPtr, JA.name, justNewString(h, f.name.description), flags: JP.configurable)
    _ = justDefineValue(h, fv.objPtr, JA.prototype, justDupped(.obj(justIDLPrototype(h, id))), flags: 0)
    return fv
}

// MARK: - Wrappers

/// GetFunctionRealm follows bound targets and proxies if the constructor supplies no object prototype.
nonisolated private func justIDLConstructorRealm(_ h: JustHeapPtr, _ constructor: JustValue) -> JustRealmPtr? {
    var target = constructor.objPtr
    while true {
        switch target.pointee.classID {
        case JustClass.boundFunction.rawValue:
            target = justBoundTarget(target).objPtr
        case JustClass.proxy.rawValue:
            guard !justProxyRevoked(target) else {
                _ = justThrow(h, .typeError, JustProxyText.revoked)
                return nil
            }
            target = justProxyRecord(target).pointee.target.objPtr
        default:
            return h.pointee.realms[Int(target.pointee.realm)] ?? h.pointee.realm
        }
    }
}

/// A new wrapper of interface `id` (owned): [[Prototype]] = the interface prototype object (or, for a constructor
/// called through a subclass, `newTarget.prototype` when that is an object), `a` = payload, `b` = mark | id, then the
/// [LegacyUnforgeable] members of `id` and its ancestors as own properties (ancestors first). `cls` 0 = the class
/// registered with `justIDLWrapperClass`, else the plain wrapper class.
nonisolated func justIDLNewWrapper(_ h: JustHeapPtr, _ id: Int, payload: UnsafeMutableRawPointer?, cls: UInt16 = 0,
                                   newTarget: JustValue = .undefined) -> JustValue {
    let c = justIDLCacheOrDie(h)
    var proto = justIDLPrototype(h, id)
    var targetPrototype = JustValue.undefined
    defer { justFree(h, targetPrototype) }
    if newTarget.isObj && newTarget.bits != c.pointee.ctors[id].bits {
        targetPrototype = justGet(h, newTarget.objPtr, JA.prototype)
        if targetPrototype.isException { return targetPrototype }
        if targetPrototype.isObj {
            proto = targetPrototype.objPtr
        } else {
            guard let targetRealm = justIDLConstructorRealm(h, newTarget) else { return .exception }
            let saved = h.pointee.realm
            if targetRealm != saved, targetRealm.pointee.idl != nil {
                let name = justIDLInterfaceRow(c, id).pointee.name
                justEnterRealm(h, targetRealm)
                if let targetID = justIDLInterfaceId(h, name) { proto = justIDLPrototype(h, targetID) }
                justEnterRealm(h, saved)
            }
        }
    }
    var k = cls
    if k == 0 { k = c.pointee.wrapperClass[id] }
    if k == 0 { k = c.pointee.plainClass }
    let v = justNewHostObject(h, class: k, proto: proto, payload: payload, word: justIDLWrapperMark | UInt64(id))
    justIDLDefineUnforgeables(h, c, v.objPtr, id)
    return v
}

nonisolated private func justIDLDefineUnforgeables(_ h: JustHeapPtr, _ c: UnsafeMutablePointer<JustIDLRealmCache>,
                                                   _ o: UnsafeMutablePointer<JustObject>, _ id: Int) {
    let row = justIDLInterfaceRow(c, id)
    if row.pointee.parent >= 0 { justIDLDefineUnforgeables(h, c, o, Int(row.pointee.parent)) }
    if !row.pointee.unforgeable.isEmpty { justIDLDefineRows(h, c, o, row.pointee.unforgeable) }
}

/// The payload word of a wrapper (the impl's node id / record pointer).
@inline(__always) nonisolated func justIDLPayload(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutableRawPointer? {
    justHostPayload(o)
}
