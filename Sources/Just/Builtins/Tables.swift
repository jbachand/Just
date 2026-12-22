// Tables.swift — JUST_PORT.md §2.13 (Core v2 contract; owner: BLT-00).
// Table-driven builtin registration (D50): POD member rows, one family per builtin, installed once
// with final attributes in JSC order. The row types below are the frozen contract; the installer
// (justInstallFamilies and friends) follows them.
//
// Conventions the installer fixes (the contract leaves them open):
//   * [[Prototype]] of the constructor / namespace object = `ctorProto`; of the prototype object = `protoProto`
//     (nil means Object.prototype, or null when `protoSlot == .objectProto`). A prototype slot that the realm
//     already filled (Object/Function/Error*/Array prototypes, created by justRealmInit) is reused, not rebuilt.
//   * `ctor == nil`, `protoSlot == nil`, `globalName != nil`: a namespace object (Math, JSON, Reflect, Atomics);
//     `statics` are its members, `ctorSlot` (if any) records it.
//   * `ctor == nil`, `protoSlot == nil`, `globalName == nil`: global members (parseInt, NaN, ...): `statics` are
//     defined on the global object, in the order `justGlobalOrderNames` gives.
//   * A constructor gets `length`, `name`, `prototype` first (JSC order), then its statics. A family whose
//     statics start with a `length` row spells those three out itself (Array: from, length, name, prototype, ...).
//   * `constructor` is defined first on the prototype unless a row for it exists (then the row's position wins).
//   * `species: true` appends `get [Symbol.species]` to the constructor.
//   * Functions made from rows carry no `length`/`name` property slots (JustObjFlags.lazyNameLength, D29): 0 B
//     until observed. A constructor's `length`/`name`/`prototype` are real properties (their order is observable).


import Foundation

nonisolated struct JustAttr: OptionSet {
    let rawValue: UInt8
    static let w = JustAttr(rawValue: 2), e = JustAttr(rawValue: 4), c = JustAttr(rawValue: 1)
}
/// symbols use JA.sym* atoms
nonisolated enum JustKey { case atom(JustAtom); case name(StaticString) }
nonisolated enum JustConst { case int(Int32), double(Double), string(StaticString), bool(Bool), undefined, intrinsic(JustIntrinsic), wellKnown(JustWellKnown) }
/// POD rows; table order = own-key order (JSC order). No closures.
nonisolated enum JustMember {
    case method(JustKey, len: UInt8, JustNativeFn, magic: Int16 = 0, attrs: JustAttr = [.w, .c])
    /// BLT-16: a method whose function `name` differs from its property key (Set.prototype.keys is named "values" in JSC).
    case methodNamed(JustKey, name: JustKey, len: UInt8, JustNativeFn, magic: Int16 = 0, attrs: JustAttr = [.w, .c])
    case getter(JustKey, JustNativeFn, magic: Int16 = 0, attrs: JustAttr = [.c])                  // name "get x" derived
    case accessor(JustKey, get: JustNativeFn, set: JustNativeFn?, magic: Int16 = 0, attrs: JustAttr = [.c])
    case constant(JustKey, JustConst, attrs: JustAttr = [])
    case alias(JustKey, of: JustKey)                                                              // same function object
    case tag(StaticString)                                                                        // @@toStringTag {C}
    case link(JustKey, JustIntrinsic, attrs: JustAttr)
    /// BLT-06: an accessor whose functions are named "get <name>" / "set <name>" instead of after the key (JSC's
    /// Iterator.prototype[@@toStringTag] accessor functions are named "get " / "set ").
    case accessorNamed(JustKey, name: StaticString, get: JustNativeFn, set: JustNativeFn?, magic: Int16 = 0, attrs: JustAttr = [.c])
}
nonisolated struct JustFamily {
    let protoSlot: JustIntrinsic?; let ctorSlot: JustIntrinsic?
    let protoProto: JustIntrinsic?; let ctorProto: JustIntrinsic
    let instanceClass: JustClass?
    let ctor: (name: StaticString, len: UInt8, fn: JustNativeFn, flags: JustNativeFlags)?
    let globalName: JustKey?
    let statics: [JustMember]; let protoMembers: [JustMember]
    let species: Bool
}
/// The one list (append a line per family). Installed in this order by justRealmInit; global key order is globalOrder.
nonisolated let justBuiltinFamilies: [JustFamily] = [
    justObjectFamily,                             // BLT-02
]
    + justIteratorPackageFamilies                 // BLT-06 (before every iterator prototype that inherits it)
    + [
    justSymbolFamily,                             // BLT-05
    justGlobalFunctionsFamily,                    // BLT-01
    justMapFamily, justSetFamily, justMapIteratorFamily, justSetIteratorFamily,   // BLT-16
    justStringFamily,                                   // BLT-18
    justMathFamily,                  // BLT-22
    justJSONFamily,                  // BLT-24 (stringify, rawJSON/isRawJSON; parse is BLT-23's)
    justArrayFamily,                 // BLT-10 (ctor, from/of/isArray, mutators, ES2023 copies) + BLT-11 rows
    justPromiseFamily,               // BLT-28 (combinators: BLT-29)
    justArrayBufferFamily, justSharedArrayBufferFamily,   // BLT-12
    justGlobalValuesFamily, justNumberFamily, justBooleanFamily, justBigIntFamily,   // BLT-21
    justDateFamily,                  // BLT-26
    justRegExpFamily, justRegExpStringIteratorFamily,   // BLT-30, BLT-31 (Symbol.* methods, %RegExpStringIteratorPrototype%)
    justStringIteratorFamily,        // BLT-20 (%StringIteratorPrototype%)
    justProxyFamily, justReflectFamily,  // BLT-08
    justWeakMapFamily, justWeakSetFamily, justWeakRefFamily, justFinalizationRegistryFamily,   // BLT-09
]
    + justErrorFamilies                           // BLT-04: Error, NativeErrors, AggregateError
    + justFunctionFamilies                        // BLT-03: Function, GeneratorFunction, AsyncFunction, AsyncGeneratorFunction
    + justGeneratorPackageFamilies                // BLT-07: AsyncIterator, Generator, AsyncGenerator, AsyncFunction
    + justTypedArrayFamilies                      // BLT-13: %TypedArray%, 12 constructors, %ArrayIteratorPrototype%
    + [justDataViewFamily]                        // BLT-14
    + [justAtomicsFamily]                         // BLT-15
    + justIntlFamilies                            // BLT-33: Intl (skipped by the installer: a lazy global, IntlCore.swift)
    + justDisposableFamilies                      // T262-DISP: SuppressedError, DisposableStack, AsyncDisposableStack
/// Test hook (BLT-16): a realm created while this is true gets none of the registered families, so installer tests
/// that build their own Map/Set/Math/... families start from a pristine realm.
nonisolated(unsafe) var justSkipBuiltinFamilies = false
/// Atom form of `justGlobalOrderNames` (CORE-02's atom generator fills it; the installer ranks by name until then).
nonisolated let justGlobalOrder: [JustAtom] = []

// MARK: - Installer

/// A global-object definition deferred so that the global's own-key order can follow `justGlobalOrderNames` exactly
/// (D51): every family collects its globals here, the installer sorts once, then defines each exactly once.
nonisolated struct JustGlobalDef {
    var atom: JustAtom; var value: JustValue; var attrs: UInt8
    var lazyCode: UInt32 = 0          // != 0: reserve a kind-lazy entry with this code (value undefined; BLT-33 Intl)
}

/// Where members go: a real object, or (for the global) the deferred list.
nonisolated struct JustMemberSink {
    var target: UnsafeMutablePointer<JustObject>
    var defs: UnsafeMutablePointer<[JustGlobalDef]>?
}

@inline(__always) nonisolated private func justRowKeyOf(_ m: JustMember) -> JustKey? {
    switch m {
    case .method(let k, _, _, _, _), .methodNamed(let k, _, _, _, _, _), .getter(let k, _, _, _), .accessor(let k, _, _, _, _), .constant(let k, _, _),
         .alias(let k, _), .link(let k, _, _), .accessorNamed(let k, _, _, _, _, _): return k
    case .tag: return nil
    }
}

nonisolated private func justKeyIsName(_ k: JustKey, _ a: JustAtom, _ s: StaticString) -> Bool {
    switch k {
    case .atom(let x): return x == a
    case .name(let n): return n.utf8CodeUnitCount == s.utf8CodeUnitCount && memcmp(n.utf8Start, s.utf8Start, n.utf8CodeUnitCount) == 0
    }
}

nonisolated private func justDefineData(_ h: JustHeapPtr, _ sink: JustMemberSink, _ a: JustAtom, _ v: JustValue, _ attrs: JustAttr) {
    if let defs = sink.defs {
        defs.pointee.append(JustGlobalDef(atom: a, value: v, attrs: attrs.rawValue))
    } else {
        let r = justDefineValue(h, sink.target, a, v, flags: UInt32(attrs.rawValue))
        precondition(r == 1, "BLT-00: builtin property defined twice or on a frozen object")
    }
}

/// The value and attributes already defined under `a` (for `.alias`); borrowed.
nonisolated private func justFindDefined(_ h: JustHeapPtr, _ sink: JustMemberSink, _ a: JustAtom) -> (JustValue, JustAttr)? {
    if let defs = sink.defs {
        for d in defs.pointee where d.atom == a { return (d.value, JustAttr(rawValue: d.attrs)) }
        return nil
    }
    let i = justShapeFind(sink.target.pointee.shape, a)
    if i < 0 { return nil }
    return (justSlot(sink.target, Int(i)).pointee, JustAttr(rawValue: justShapePropFlags(sink.target.pointee.shape, i) & 7))
}

nonisolated private func justConstValue(_ h: JustHeapPtr, _ c: JustConst) -> JustValue {
    switch c {
    case .int(let i): return .int(i)
    case .double(let d): return justNumber(d)
    case .bool(let b): return .bool(b)
    case .undefined: return .undefined
    case .string(let s):
        if s.isASCII { return justNewStringASCII(h, s) }
        return justNewString(h, s.description)
    case .wellKnown(let wk): return justWellKnownSymbol(h, justWellKnownAtom(h, wk))
    case .intrinsic(let i):
        let v = justIntrinsic(h, i)
        precondition(v.isObj, "BLT-00: constant refers to an intrinsic that is not installed yet (family order)")
        return justDupped(v)
    }
}

/// Defines one row on `sink`. Each property is defined once, with its final attributes.
nonisolated func justDefineMember(_ h: JustHeapPtr, _ sink: JustMemberSink, _ m: JustMember) {
    switch m {
    case .method(let k, let len, let fn, let magic, let attrs):
        let a = justKeyAtom(h, k)
        let f = justNewBuiltinFunction(h, fn, name: justFunctionNameAtom(h, a), length: Int(len), magic: magic)
        justDefineData(h, sink, a, f, attrs)
    case .methodNamed(let k, let name, let len, let fn, let magic, let attrs):
        let f = justNewBuiltinFunction(h, fn, name: justKeyAtom(h, name), length: Int(len), magic: magic)
        justDefineData(h, sink, justKeyAtom(h, k), f, attrs)
    case .getter(let k, let fn, let magic, let attrs):
        let a = justKeyAtom(h, k)
        let g = justNewBuiltinFunction(h, fn, name: justAccessorNameAtom(h, a, "get "), length: 0, magic: magic, flags: [.getter])
        precondition(sink.defs == nil, "BLT-00: accessor on the global object is DOM's (lazy interface table)")
        _ = justDefineAccessor(h, sink.target, a, getter: g, setter: .undefined, flags: UInt32(attrs.rawValue))
    case .accessor(let k, let gfn, let sfn, let magic, let attrs):
        let a = justKeyAtom(h, k)
        let g = justNewBuiltinFunction(h, gfn, name: justAccessorNameAtom(h, a, "get "), length: 0, magic: magic, flags: [.getter])
        // Every JSC setter has length 1 except `set __proto__` (0, golden snapshot).
        let slen = a == JA.__proto__ ? 0 : 1
        let s = sfn.map { justNewBuiltinFunction(h, $0, name: justAccessorNameAtom(h, a, "set "), length: slen, magic: magic, flags: [.setter]) } ?? .undefined
        precondition(sink.defs == nil, "BLT-00: accessor on the global object is DOM's (lazy interface table)")
        _ = justDefineAccessor(h, sink.target, a, getter: g, setter: s, flags: UInt32(attrs.rawValue))
    case .accessorNamed(let k, let name, let gfn, let sfn, let magic, let attrs):
        precondition(sink.defs == nil, "BLT-00: accessor on the global object is DOM's (lazy interface table)")
        let g = justNewBuiltinFunction(h, gfn, name: justAtom(h, "get " + name.description), length: 0, magic: magic, flags: [.getter])
        let s = sfn.map { justNewBuiltinFunction(h, $0, name: justAtom(h, "set " + name.description), length: 1, magic: magic, flags: [.setter]) } ?? .undefined
        _ = justDefineAccessor(h, sink.target, justKeyAtom(h, k), getter: g, setter: s, flags: UInt32(attrs.rawValue))
    case .constant(let k, let c, let attrs):
        justDefineData(h, sink, justKeyAtom(h, k), justConstValue(h, c), attrs)
    case .alias(let k, let of):
        guard let (v, attrs) = justFindDefined(h, sink, justKeyAtom(h, of)) else {
            preconditionFailure("BLT-00: alias target must be defined earlier in the same table")
        }
        justDefineData(h, sink, justKeyAtom(h, k), justDupped(v), attrs)
    case .tag(let s):
        justDefineData(h, sink, justWellKnownAtom(h, .toStringTag), justConstValue(h, .string(s)), [.c])
    case .link(let k, let i, let attrs):
        justDefineData(h, sink, justKeyAtom(h, k), justConstValue(h, .intrinsic(i)), attrs)
    }
}

/// Defines `rows` in order on an existing object (the entry point for ad-hoc tables: DOM interfaces, host objects).
nonisolated func justDefineMembers(_ h: JustHeapPtr, _ target: UnsafeMutablePointer<JustObject>, _ rows: [JustMember]) {
    let sink = JustMemberSink(target: target, defs: nil)
    for m in rows { justDefineMember(h, sink, m) }
}

/// A new object whose prototype is `p`, for the prototype/ctor objects of a family (class payload set up by instanceClass).
nonisolated private func justMakePrototypeObject(_ h: JustHeapPtr, _ f: JustFamily, parent: UnsafeMutablePointer<JustObject>?)
    -> UnsafeMutablePointer<JustObject> {
    // Prototype objects that are instances of their own class (ES: Number.prototype is a Number object, ...).
    switch f.instanceClass {
    case .some(.number):
        let o = justNewObject(h, proto: parent, class: .number); o.pointee.a = JustValue.int(0).bits; return o
    case .some(.boolean):
        let o = justNewObject(h, proto: parent, class: .boolean); o.pointee.a = JustValue.falseValue.bits; return o
    case .some(.string):
        let o = justNewObject(h, proto: parent, class: .string); o.pointee.a = justNewStringASCII(h, "").bits; return o
    default:
        return justNewObject(h, proto: parent)
    }
}

/// Installs one family into the current realm. Global-bound definitions are appended to `defs` (nil = define directly).
nonisolated func justInstallFamily(_ h: JustHeapPtr, _ f: JustFamily, defs: UnsafeMutablePointer<[JustGlobalDef]>?) {
    let realm = h.pointee.realm
    let intr = realm.pointee.intrinsics
    // -- prototype object
    var protoObj: UnsafeMutablePointer<JustObject>? = nil
    if let ps = f.protoSlot {
        if let existing = justIntrinsicObject(h, ps) {
            protoObj = existing
        } else {
            var parent: UnsafeMutablePointer<JustObject>? = nil
            if ps != .objectProto {
                parent = justIntrinsicObject(h, f.protoProto ?? .objectProto)
                if parent == nil, f.protoProto == .iteratorProto { parent = justIteratorProtoObject(h) }   // BLT-16: until the Iterator family lands
                precondition(parent != nil, "BLT-00: prototype's parent is not installed yet (family order)")
            }
            let p = justMakePrototypeObject(h, f, parent: parent)
            intr[Int(ps.rawValue)] = .obj(p)           // owned by the realm
            protoObj = p
        }
        if let cls = f.instanceClass { h.pointee.classes[Int(cls.rawValue)].protoSlot = ps.rawValue }
    }
    // -- constructor / namespace object
    var holder: UnsafeMutablePointer<JustObject>? = nil           // the object that carries `statics`
    let sink: JustMemberSink
    if let c = f.ctor {
        let nameAtom = c.name.withUTF8Buffer { justAtomFromUTF8(h, $0) }
        let fv = justNewNative(h, c.fn, name: nameAtom, length: Int(c.len), flags: c.flags)
        let co = fv.objPtr
        if f.ctorProto != .functionProto {
            // BLT-07: %GeneratorFunction% & co inherit %Function%; Function.prototype until BLT-03 installs it.
            let fallback = f.ctorProto == .functionCtor ? justIntrinsicObject(h, .functionProto) : nil
            guard let p = justIntrinsicObject(h, f.ctorProto) ?? fallback else { preconditionFailure("BLT-00: ctorProto not installed yet") }
            justSetInitialProto(h, co, p)
        }
        if let cs = f.ctorSlot { intr[Int(cs.rawValue)] = fv; justDup(fv) }
        holder = co
        sink = JustMemberSink(target: co, defs: nil)
        // A `length` row anywhere in the statics: the family spells length/name/prototype out at their JSC positions
        // (Object: after fromEntries; Array: after from).
        var manual = false
        for m in f.statics { if case .constant(let k, _, _) = m, justKeyIsName(k, JA.length, "length") { manual = true; break } }
        if !manual {
            justDefineData(h, sink, JA.length, .int(Int32(c.len)), [.c])
            justDefineData(h, sink, JA.name, justNewString(h, c.name.description), [.c])
            if let po = protoObj { justDefineData(h, sink, JA.prototype, justDupped(.obj(po)), []) }
        }
    } else if f.protoSlot == nil, f.globalName != nil {
        guard let parent = justIntrinsicObject(h, f.ctorProto) else { preconditionFailure("BLT-00: namespace parent not installed") }
        let ns = justNewObject(h, proto: parent)
        let nv = JustValue.obj(ns)
        if let cs = f.ctorSlot { intr[Int(cs.rawValue)] = nv; justDup(nv) }
        holder = ns
        sink = JustMemberSink(target: ns, defs: nil)
    } else if f.protoSlot == nil, f.ctor == nil {
        sink = JustMemberSink(target: realm.pointee.global, defs: defs)      // global members
    } else {
        sink = JustMemberSink(target: protoObj!, defs: nil)                  // prototype-only family
    }
    // -- statics
    for m in f.statics { justDefineMember(h, sink, m) }
    if f.species, let co = holder {
        let g = justNewBuiltinFunction(h, justSpeciesGetter, name: justAtom(h, "get [Symbol.species]"), length: 0, flags: [.getter])
        _ = justDefineAccessor(h, co, justWellKnownAtom(h, .species), getter: g, setter: .undefined, flags: UInt32(JustAttr.c.rawValue))
    }
    // -- prototype members
    if let po = protoObj, f.ctor != nil || !f.protoMembers.isEmpty {
        var hasCtorRow = false
        for m in f.protoMembers { if let k = justRowKeyOf(m), justKeyIsName(k, JA.constructor, "constructor") { hasCtorRow = true; break } }
        let ps = JustMemberSink(target: po, defs: nil)
        if let co = holder, f.ctor != nil, !hasCtorRow {
            justDefineData(h, ps, JA.constructor, justDupped(.obj(co)), [.w, .c])
        }
        for m in f.protoMembers { justDefineMember(h, ps, m) }
    }
    // -- global binding; then drop the creation reference (the realm slot and the global hold their own)
    if let o = holder {
        if let gn = f.globalName {
            justDefineData(h, JustMemberSink(target: realm.pointee.global, defs: defs), justKeyAtom(h, gn), justDupped(.obj(o)), [.w, .c])
        }
        justFree(h, .obj(o))
    }
}

/// Installs `families` in order into the current realm and then the collected globals, once each, in `order` (D50, D51).
/// `globalThis: true` adds the global's own `globalThis` (ES 19.1: {W, C}, the global object itself) to the deferred
/// list so it lands at jsc's position (FIX-01).
nonisolated func justInstallFamilies(_ h: JustHeapPtr, _ families: [JustFamily], order: [StaticString], globalThis: Bool = false) {
    var defs: [JustGlobalDef] = []
    withUnsafeMutablePointer(to: &defs) { dp in
        var intl = false
        for f in families {
            if justFamilyIsIntl(f) { intl = true; continue }      // BLT-33: Intl is installed on first touch
            justInstallFamily(h, f, defs: dp)
        }
        if intl { dp.pointee.append(JustGlobalDef(atom: justAtom(h, "Intl"), value: .undefined, attrs: JustAttr([.w, .c]).rawValue, lazyCode: justIntlLazyCode)) }
    }
    if globalThis {
        defs.append(JustGlobalDef(atom: justStaticAtom(h, "WebAssembly"), value: .undefined,
                                  attrs: JustAttr([.w, .c]).rawValue, lazyCode: justWasmLazyCode))
        let gv = JustValue.obj(h.pointee.realm.pointee.global); justDup(gv)
        defs.append(JustGlobalDef(atom: JA.globalThis, value: gv, attrs: JustAttr([.w, .c]).rawValue))
    }
    if defs.isEmpty { return }
    var rank: [JustAtom: Int] = [:]
    rank.reserveCapacity(order.count)
    for (i, n) in order.enumerated() { rank[n.withUTF8Buffer { justAtomFromUTF8(h, $0) }] = i }
    // Stable: unknown names (host globals) follow the ranked ones in encounter order.
    let sorted = defs.enumerated().sorted { l, r in
        let a = rank[l.element.atom] ?? Int.max, b = rank[r.element.atom] ?? Int.max
        return a != b ? a < b : l.offset < r.offset
    }
    let g = h.pointee.realm.pointee.global
    for (_, d) in sorted {
        if d.lazyCode != 0 {
            justShapeAddOwn(h, g, d.atom, UInt8(JP.wc | JP.kindLazy), .int(Int32(bitPattern: d.lazyCode)))
            g.pointee.flags |= JustObjFlags.membersPending
            continue
        }
        let r = justDefineValue(h, g, d.atom, d.value, flags: UInt32(d.attrs))
        precondition(r == 1, "BLT-00: global defined twice")
    }
}

/// Test seam: the installer tests build realms without the registered families (they install their own tables).
nonisolated(unsafe) var justInstallRegisteredBuiltins = true

/// justRealmInit's tail: install every registered family into realm `r`.
nonisolated func justInstallBuiltins(_ h: JustHeapPtr, _ r: JustRealmPtr) {
    if justBuiltinFamilies.isEmpty || !justInstallRegisteredBuiltins || justSkipBuiltinFamilies { return }
    let saved = h.pointee.realm
    justEnterRealm(h, r)
    justFunctionRealmPrepare(h)   // BLT-03: Function.prototype callable in place, %ThrowTypeError%
    justInstallFamilies(h, justBuiltinFamilies, order: justGlobalOrderNames, globalThis: true)
    justLinkNumberParseFunctions(h)          // BLT-21: Number.parseInt/parseFloat === the globals (BLT-01)
    justLinkEval(h)                          // CORE-21: %eval% (direct eval is a call of exactly this object)
    justLinkArrayIterate(h)                  // BLT-11: %Array.prototype.values% slot, Array.prototype[@@unscopables]
    justGuardIterationHolders(h)             // MISC-02: CORE-19's protector holders take the guarded-write path
    justEnterRealm(h, saved)
}
