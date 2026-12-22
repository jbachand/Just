// Symbol.swift — BLT-05: the Symbol constructor, Symbol.for/keyFor, the well-known symbol statics and
// Symbol.prototype (description, toString, valueOf, @@toPrimitive, @@toStringTag). Behaviour and error texts match
// JavaScriptCore (probed with jsc). Symbol cells and the registry live in Runtime/Symbol.swift (CORE-02).
//
// Own-key order (jsc): statics `for keyFor length name prototype hasInstance isConcatSpreadable asyncIterator
// iterator match matchAll replace search species split toPrimitive toStringTag unscopables`; prototype
// `description toString valueOf constructor @@toPrimitive @@toStringTag`.

import Foundation

// MARK: this-value helpers

/// thisSymbolValue: the symbol cell of a primitive symbol or of a Symbol wrapper (borrowed), nil otherwise.
@inline(__always) nonisolated private func justThisSymbol(_ this: UInt64) -> UnsafeMutablePointer<JustSymbol>? {
    let v = JustValue(bits: this)
    if v.isSymbol { return v.symPtr }
    if v.isObj, v.objPtr.pointee.classID == JustClass.symbol.rawValue {
        let b = justBoxedValue(v.objPtr)
        if b.isSymbol { return b.symPtr }
    }
    return nil
}

/// "Symbol.prototype.toString requires that |this| be a symbol or a symbol object" (jsc; @@toPrimitive reports valueOf).
@inline(never) nonisolated private func justThrowThisNotSymbol(_ h: JustHeapPtr, _ method: StaticString) -> UInt64 {
    justThrow(h, .typeError, "Symbol.prototype." + method.description + " requires that |this| be a symbol or a symbol object").bits
}

// MARK: Symbol / Symbol.for / Symbol.keyFor

/// `Symbol(description)`. A [[Construct]] call (jsc: "function is not a constructor") throws.
nonisolated private let justSymbolCtor: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    if justIsConstruct(argc) { return justThrowAppended(h, .typeError, "function is not a constructor", JustAppender.evaluating).bits }   // PARSE-24: "(evaluating 'new X()')"
    let d = justArg(argv, argc, 0)
    if d.isUndefined { return justNewSymbol(h, description: .undefined).bits }
    let s = justToString(h, d)
    if s.isException { return s.bits }
    return justNewSymbol(h, description: s).bits          // consumes s
}

/// `Symbol.for(key)`: ToString(key), then the registry (one symbol per key for the life of the heap).
nonisolated private let justSymbolForFn: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let k = justToString(h, justArg(argv, argc, 0))
    if k.isException { return k.bits }
    defer { justFree(h, k) }
    return justSymbolFor(h, k).bits
}

/// `Symbol.keyFor(sym)`: the registry key, or undefined for unregistered / well-known symbols.
nonisolated private let justSymbolKeyForFn: JustNativeFn = { hp, _, argv, argc, _ in
    let h = justHeap(hp)
    let s = justArg(argv, argc, 0)
    if !s.isSymbol { return justThrow(h, .typeError, "Symbol.keyFor requires that the first argument be a symbol").bits }
    return justSymbolKeyFor(h, s).bits
}

// MARK: Symbol.prototype

nonisolated private let justSymbolDescription: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let s = justThisSymbol(this) else { return justThrowThisNotSymbol(h, "description") }
    return justDupped(s.pointee.description).bits
}

/// `Symbol(desc)` text of a symbol (owned string).
nonisolated func justSymbolDescriptiveString(_ h: JustHeapPtr, _ s: UnsafeMutablePointer<JustSymbol>) -> JustValue {
    var b = JustStringBuilder(h, capacity: 16)
    b.append(ascii: "Symbol(")
    let d = s.pointee.description
    if d.isString { b.append(string: d) }
    b.append(unit: 0x29)
    return b.finish()
}

nonisolated private let justSymbolToString: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let s = justThisSymbol(this) else { return justThrowThisNotSymbol(h, "toString") }
    return justSymbolDescriptiveString(h, s).bits
}

nonisolated private let justSymbolValueOf: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let s = justThisSymbol(this) else { return justThrowThisNotSymbol(h, "valueOf") }
    let v = JustValue.symbol(s)
    justDup(v)
    return v.bits
}

/// `Symbol.prototype[@@toPrimitive]`: same as valueOf, and jsc names valueOf in its error.
nonisolated private let justSymbolToPrimitive: JustNativeFn = { hp, this, _, _, _ in
    let h = justHeap(hp)
    guard let s = justThisSymbol(this) else { return justThrowThisNotSymbol(h, "valueOf") }
    let v = JustValue.symbol(s)
    justDup(v)
    return v.bits
}

// MARK: Family

nonisolated private func justWK(_ name: StaticString, _ wk: JustWellKnown) -> JustMember {
    .constant(.name(name), .wellKnown(wk), attrs: [])
}

nonisolated let justSymbolFamily = JustFamily(
    protoSlot: .symbolProto, ctorSlot: .symbolCtor, protoProto: nil, ctorProto: .functionProto,
    instanceClass: .symbol,
    ctor: (name: "Symbol", len: 0, fn: justSymbolCtor, flags: [.constructor]),
    globalName: .name("Symbol"),
    statics: [
        .method(.name("for"), len: 1, justSymbolForFn),
        .method(.name("keyFor"), len: 1, justSymbolKeyForFn),
        .constant(.atom(JA.length), .int(0), attrs: [.c]),            // spelled out: for/keyFor precede length/name/prototype
        .constant(.atom(JA.name), .string("Symbol"), attrs: [.c]),
        .link(.atom(JA.prototype), .symbolProto, attrs: []),
        justWK("hasInstance", .hasInstance), justWK("isConcatSpreadable", .isConcatSpreadable),
        justWK("asyncIterator", .asyncIterator), justWK("iterator", .iterator), justWK("match", .match),
        justWK("matchAll", .matchAll), justWK("replace", .replace), justWK("search", .search),
        justWK("species", .species), justWK("split", .split), justWK("toPrimitive", .toPrimitive),
        justWK("toStringTag", .toStringTag), justWK("unscopables", .unscopables),
        justWK("dispose", .dispose), justWK("asyncDispose", .asyncDispose),     // T262-DISP
    ],
    protoMembers: [
        .getter(.name("description"), justSymbolDescription),
        .method(.name("toString"), len: 0, justSymbolToString),
        .method(.name("valueOf"), len: 0, justSymbolValueOf),
        .link(.atom(JA.constructor), .symbolCtor, attrs: [.w, .c]),
        .method(.atom(JA.symToPrimitive), len: 1, justSymbolToPrimitive, attrs: [.c]),
        .tag("Symbol"),
    ],
    species: false)
