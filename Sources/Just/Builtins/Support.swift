// Support.swift — BLT-00: the helpers every builtin family shares (keys, native construction, species getter,
// brand-check and constructor-call errors). Pure plumbing over the Core v2 contract; no per-family logic.

import Foundation

// MARK: Keys and names

/// Atom for a static name (interned once; atoms are immortal, D30).
@inline(__always) nonisolated func justStaticAtom(_ h: JustHeapPtr, _ s: StaticString) -> JustAtom {
    s.withUTF8Buffer { justAtomFromUTF8(h, $0) }
}

@inline(__always) nonisolated func justKeyAtom(_ h: JustHeapPtr, _ k: JustKey) -> JustAtom {
    switch k {
    case .atom(let a): return a
    case .name(let s): return justStaticAtom(h, s)
    }
}

/// The `name` atom of a function that implements property `a`: the key itself for strings, "[description]" for symbols.
nonisolated func justFunctionNameAtom(_ h: JustHeapPtr, _ a: JustAtom) -> JustAtom {
    if justAtomKind(h, a) == .symbol {                                     // CORE-02: description text
        let v = justAtomToValue(h, a)                                        // SetFunctionName 2.b: no description -> ""
        let noDesc = v.isSymbol && v.symPtr.pointee.description.isUndefined
        justFree(h, v)
        return noDesc ? JA.emptyString : justAtom(h, "[" + justAtomToSwiftString(h, a) + "]")
    }
    return a
}

/// "get x" / "set x" (`[Symbol.species]` keys: "get [Symbol.species]").
nonisolated func justAccessorNameAtom(_ h: JustHeapPtr, _ a: JustAtom, _ prefix: StaticString) -> JustAtom {
    let base = justFunctionNameAtom(h, a)
    return justAtom(h, prefix.description + justAtomToSwiftString(h, base))
}

/// Well-known symbols the tables refer to (Symbol.* statics). CORE-02 replaces the body with `JA.sym*` constants.
nonisolated enum JustWellKnown: UInt8 {
    case asyncIterator, hasInstance, isConcatSpreadable, iterator, match, matchAll, replace, search, species,
         split, toPrimitive, toStringTag, unscopables, dispose, asyncDispose
}
nonisolated func justWellKnownAtom(_ h: JustHeapPtr, _ wk: JustWellKnown) -> JustAtom {
    switch wk {                                    // CORE-02's predefined symbol atoms (DOM-15: `.tag` rows need it)
    case .asyncIterator: return JA.symAsyncIterator
    case .hasInstance: return JA.symHasInstance
    case .isConcatSpreadable: return JA.symIsConcatSpreadable
    case .iterator: return JA.symIterator
    case .match: return JA.symMatch
    case .matchAll: return JA.symMatchAll
    case .replace: return JA.symReplace
    case .search: return JA.symSearch
    case .species: return JA.symSpecies
    case .split: return JA.symSplit
    case .toPrimitive: return JA.symToPrimitive
    case .toStringTag: return JA.symToStringTag
    case .unscopables: return JA.symUnscopables
    case .dispose: return JA.symDispose
    case .asyncDispose: return JA.symAsyncDispose
    }
}

// MARK: Native function construction

/// A native for a table row: its `length`/`name` are synthesised on first own-key observation (D29), so it
/// owns no property slots until then.
nonisolated func justNewBuiltinFunction(_ h: JustHeapPtr, _ fn: JustNativeFn, name: JustAtom, length: Int, magic: Int16 = 0,
                                        flags: JustNativeFlags = []) -> JustValue {
    let f = justNewNative(h, fn, name: name, length: length, magic: magic, flags: flags)
    f.objPtr.pointee.flags |= JustObjFlags.lazyNameLength
    return f
}

/// Re-roots a fresh object (no own properties yet) under a different [[Prototype]].
nonisolated func justSetInitialProto(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ proto: UnsafeMutablePointer<JustObject>) {
    precondition(o.pointee.shape.pointee.count == 0, "justSetInitialProto: object already has properties")
    let s = justRootShape(h, proto: proto, classKey: o.pointee.shape.pointee.classKey)
    s.pointee.rc &+= 1
    o.pointee.shape.pointee.rc &-= 1
    o.pointee.shape = s
}

/// `get [Symbol.species]`: returns `this` (ES 22.1.2.5 and every other species getter).
nonisolated let justSpeciesGetter: JustNativeFn = { _, this, _, _, _ in
    let v = JustValue(bits: this)
    justDup(v)
    return v.bits
}

// MARK: Errors every family raises (JSC texts, verified against jsc)

/// `Map()` without new: "calling Map constructor without new is invalid".
@inline(never) nonisolated func justThrowRequiresNew(_ h: JustHeapPtr, _ name: StaticString) -> JustValue {
    justThrow(h, .typeError, "calling " + name.description + " constructor without new is invalid")
}
/// `Map.prototype.get.call({})`: "Map operation called on non-Map object".
@inline(never) nonisolated func justThrowNonClass(_ h: JustHeapPtr, _ name: StaticString) -> JustValue {
    justThrow(h, .typeError, name.description + " operation called on non-" + name.description + " object")
}

/// `this` as an object of class `cls` (borrowed pointer), nil when it is not.
@inline(__always) nonisolated func justThisOfClass(_ this: UInt64, _ cls: JustClass) -> UnsafeMutablePointer<JustObject>? {
    let v = JustValue(bits: this)
    guard v.isObj, v.objPtr.pointee.classID == cls.rawValue else { return nil }
    return v.objPtr
}

/// The i-th argument, or `d` when absent (borrowed).
@inline(__always) nonisolated func justArgOr(_ argv: UnsafeMutableRawPointer, _ argc: Int32, _ i: Int, _ d: JustValue) -> JustValue {
    i < justArgc(argc) ? justArg(argv, argc, i) : d
}
