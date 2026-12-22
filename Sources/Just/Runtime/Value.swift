// Value.swift — JUST_PORT.md §2.1 (Core v2 contract; owner after CORE-00: CORE-01).
// The 8-byte NaN-boxed value, refcounting entry points and the pure value predicates.
//
// Frozen by CORE-00: signatures change only by issue + editor approval (JUST_PORT.md §2).

import Foundation

/// The 8-byte NaN-boxed value. Doubles are canonical: every NaN is 0x7FF8_0000_0000_0000,
/// so any top-16 tag >= 0xFFF9 is a non-double.
public nonisolated struct JustValue: Equatable {
    var bits: UInt64
    @inline(__always) init(bits: UInt64) { self.bits = bits }

    static let tagInt: UInt64 = 0xFFF9      // payload: Int32
    static let tagBool: UInt64 = 0xFFFA     // payload: 0/1
    static let tagMisc: UInt64 = 0xFFFB     // payload: 0 undefined, 1 null, 2 uninitialized (TDZ and array hole), 3 exception
    static let tagObj: UInt64 = 0xFFFC      // UnsafeMutablePointer<JustObject>
    static let tagString: UInt64 = 0xFFFD   // UnsafeMutablePointer<JustString>
    static let tagBigInt: UInt64 = 0xFFFE   // UnsafeMutablePointer<JustBigInt>
    static let tagSymbol: UInt64 = 0xFFFF   // UnsafeMutablePointer<JustSymbol>

    // Public for embedders (API/Embedding.swift documents them): the three constants, `bool(_:)` and the `is…` tests.
    public static let undefined = JustValue(bits: tagMisc << 48)
    public static let null = JustValue(bits: (tagMisc << 48) | 1)
    static let uninitialized = JustValue(bits: (tagMisc << 48) | 2)
    public static let exception = JustValue(bits: (tagMisc << 48) | 3)
    static let trueValue = JustValue(bits: (tagBool << 48) | 1)
    static let falseValue = JustValue(bits: tagBool << 48)

    @inline(__always) static func int(_ i: Int32) -> JustValue {
        JustValue(bits: (tagInt << 48) | UInt64(UInt32(bitPattern: i)))
    }
    @inline(__always) public static func bool(_ b: Bool) -> JustValue { b ? trueValue : falseValue }
    /// Canonicalises NaN. Use for any double that did not come from arithmetic on canonical inputs.
    @inline(__always) static func double(_ d: Double) -> JustValue {
        d.isNaN ? JustValue(bits: 0x7FF8_0000_0000_0000) : JustValue(bits: d.bitPattern)
    }
    /// Arithmetic result on canonical inputs (no NaN canonicalisation needed): on arm64 a NaN
    /// produced from canonical inputs is the default NaN (tag below tagInt).
    @inline(__always) static func arith(_ d: Double) -> JustValue { JustValue(bits: d.bitPattern) }
    @inline(__always) static func obj(_ p: UnsafeMutablePointer<JustObject>) -> JustValue {
        JustValue(bits: (tagObj << 48) | UInt64(UInt(bitPattern: p)))
    }
    @inline(__always) static func string(_ p: UnsafeMutablePointer<JustString>) -> JustValue {
        JustValue(bits: (tagString << 48) | UInt64(UInt(bitPattern: p)))
    }
    @inline(__always) static func bigint(_ p: UnsafeMutablePointer<JustBigInt>) -> JustValue {
        JustValue(bits: (tagBigInt << 48) | UInt64(UInt(bitPattern: p)))
    }
    @inline(__always) static func symbol(_ p: UnsafeMutablePointer<JustSymbol>) -> JustValue {
        JustValue(bits: (tagSymbol << 48) | UInt64(UInt(bitPattern: p)))
    }

    @inline(__always) var tag: UInt64 { bits >> 48 }
    @inline(__always) var isInt: Bool { tag == JustValue.tagInt }
    @inline(__always) var isDouble: Bool { tag < JustValue.tagInt }
    @inline(__always) public var isNumber: Bool { tag <= JustValue.tagInt }
    @inline(__always) public var isBool: Bool { tag == JustValue.tagBool }
    @inline(__always) public var isUndefined: Bool { bits == JustValue.undefined.bits }
    @inline(__always) public var isNull: Bool { bits == JustValue.null.bits }
    @inline(__always) var isUndefinedOrNull: Bool { bits == JustValue.undefined.bits || bits == JustValue.null.bits }
    @inline(__always) var isUninitialized: Bool { bits == JustValue.uninitialized.bits }
    @inline(__always) public var isException: Bool { bits == JustValue.exception.bits }
    @inline(__always) var isObj: Bool { tag == JustValue.tagObj }
    @inline(__always) public var isString: Bool { tag == JustValue.tagString }
    @inline(__always) public var isBigInt: Bool { tag == JustValue.tagBigInt }
    @inline(__always) public var isSymbol: Bool { tag == JustValue.tagSymbol }
    /// Refcounted cell (object, string, bigint, symbol): one compare, `tag >= tagObj`.
    @inline(__always) var isCell: Bool { tag >= JustValue.tagObj }   // shares the tag shift with the other tests

    // Unchecked payload accessors: test the tag first.
    @inline(__always) var int32: Int32 { Int32(truncatingIfNeeded: bits) }
    @inline(__always) var dbl: Double { Double(bitPattern: bits) }
    /// int or double
    @inline(__always) var number: Double { isInt ? Double(int32) : dbl }
    @inline(__always) var boolValue: Bool { bits & 1 != 0 }
    @inline(__always) var objPtr: UnsafeMutablePointer<JustObject> {
        UnsafeMutablePointer<JustObject>(bitPattern: UInt(truncatingIfNeeded: bits & 0x0000_FFFF_FFFF_FFFF)).unsafelyUnwrapped
    }
    @inline(__always) var strPtr: UnsafeMutablePointer<JustString> {
        UnsafeMutablePointer<JustString>(bitPattern: UInt(truncatingIfNeeded: bits & 0x0000_FFFF_FFFF_FFFF)).unsafelyUnwrapped
    }
    @inline(__always) var bigPtr: UnsafeMutablePointer<JustBigInt> {
        UnsafeMutablePointer<JustBigInt>(bitPattern: UInt(truncatingIfNeeded: bits & 0x0000_FFFF_FFFF_FFFF)).unsafelyUnwrapped
    }
    @inline(__always) var symPtr: UnsafeMutablePointer<JustSymbol> {
        UnsafeMutablePointer<JustSymbol>(bitPattern: UInt(truncatingIfNeeded: bits & 0x0000_FFFF_FFFF_FFFF)).unsafelyUnwrapped
    }
    /// The cell's refcount word (offset 0 of every cell).
    @inline(__always) var cellRC: UnsafeMutablePointer<Int32> {
        UnsafeMutablePointer<Int32>(bitPattern: UInt(truncatingIfNeeded: bits & 0x0000_FFFF_FFFF_FFFF)).unsafelyUnwrapped
    }
}

// MARK: Reference counting

/// +1 on a cell; no-op for immediates.
@inline(__always) nonisolated func justDup(_ v: JustValue) {
    if v.isCell { v.cellRC.pointee &+= 1 }
}

/// `justDup(v); return v` for expression position.
@inline(__always) nonisolated func justDupped(_ v: JustValue) -> JustValue { justDup(v); return v }

/// -1 on a cell; frees at zero through `justFreeCell` (objects: the iterative worklist, Free.swift). One cold
/// call site per inlined free keeps the hot loops small (the tag dispatch is behind the call, not at every site).
@inline(__always) nonisolated func justFree(_ h: JustHeapPtr, _ v: JustValue) {
    if v.isCell {
        let rc = v.cellRC
        rc.pointee &-= 1
        if rc.pointee == 0 { justFreeCell(h, v) }
    }
}

/// Immortal refcount: cells created with this never reach zero (atoms' strings, snapshot cells).
nonisolated let justImmortalRC: Int32 = 0x4000_0000

// MARK: Numbers

/// Number result normalisation: Int32 when integral, in range and not -0, else double.
@inline(__always) nonisolated func justNumber(_ d: Double) -> JustValue {
    if let i = Int32(exactly: d), !(d == 0 && d.sign == .minus) { return .int(i) }
    return .double(d)
}

nonisolated func justNumberFromInt64(_ x: Int64) -> JustValue {
    if let i = Int32(exactly: x) { return .int(i) }
    return .double(Double(x))
}

nonisolated func justNumberFromUInt32(_ x: UInt32) -> JustValue {
    x <= UInt32(Int32.max) ? .int(Int32(x)) : .double(Double(x))
}

/// ECMAScript ToInt32 of a double (§7.1.6): NaN and ±Infinity are 0; truncate, then modulo 2^32.
nonisolated func justDoubleToInt32(_ d: Double) -> Int32 {
    // In range: ToInt32 is truncation (NaN fails both compares and takes the general path).
    if d > -2147483649.0 && d < 2147483648.0 { return Int32(d) }
    if d.isNaN || d.isInfinite || d == 0 { return 0 }
    let rem = d.truncatingRemainder(dividingBy: 4294967296.0)
    if rem.isNaN || rem.isInfinite || rem > 9.2e18 || rem < -9.2e18 { return 0 }
    return Int32(bitPattern: UInt32(truncatingIfNeeded: Int64(rem)))
}

// MARK: Pure predicates (no JS runs)

/// ToBoolean (§7.1.2).
nonisolated func justToBoolean(_ v: JustValue) -> Bool {
    switch v.tag {
    case JustValue.tagBool: return v.bits & 1 != 0
    case JustValue.tagInt: return v.int32 != 0
    case JustValue.tagMisc: return false
    case JustValue.tagObj: return !justIsHTMLDDA(v.objPtr)       // IsHTMLDDA (CORE-24)
    case JustValue.tagSymbol: return true
    case JustValue.tagString: return v.strPtr.pointee.length != 0
    case JustValue.tagBigInt: return v.bigPtr.pointee.count != 0
    default: let d = v.dbl; return d == d && d != 0
    }
}

/// Same type, non-number, non-string, non-bigint: identity of the canonical bits.
@inline(__always) nonisolated private func justSameNonNumber(_ a: JustValue, _ b: JustValue) -> Bool? {
    if a.isString && b.isString { return justStringEqualsCells(a.strPtr, b.strPtr) }
    if a.isBigInt && b.isBigInt { return justBigIntEqualsCells(a.bigPtr, b.bigPtr) }
    if a.isNumber || b.isNumber { return nil }
    return a.bits == b.bits
}

/// SameValue (§7.2.10): NaN is NaN, +0 is not -0; int and double encodings of one number are equal (D6).
nonisolated func justSameValue(_ a: JustValue, _ b: JustValue) -> Bool {
    if a.isNumber && b.isNumber {
        let x = a.number, y = b.number
        if x.isNaN { return y.isNaN }
        return x == y && x.sign == y.sign
    }
    return justSameNonNumber(a, b) ?? false
}

/// SameValueZero (§7.2.11).
nonisolated func justSameValueZero(_ a: JustValue, _ b: JustValue) -> Bool {
    if a.isNumber && b.isNumber {
        let x = a.number, y = b.number
        return x == y || (x.isNaN && y.isNaN)
    }
    return justSameNonNumber(a, b) ?? false
}

/// IsStrictlyEqual (§7.2.15).
nonisolated func justStrictEquals(_ a: JustValue, _ b: JustValue) -> Bool {
    if a.isNumber && b.isNumber { return a.number == b.number }
    return justSameNonNumber(a, b) ?? false
}

// MARK: typeof classification (language/expressions/typeof)

/// The result classes of `typeof`, in the order of the heap's interned `typeofStrings[8]` (CORE-03 builds the table;
/// the VM op indexes it with this raw value). Pure: no allocation, no JS.
nonisolated enum JustTypeof: UInt8 {
    case undefined = 0, object, boolean, number, string, function, symbol, bigint
}

/// ES `typeof` class of `v`. null is "object"; a callable object (class table flag) is "function".
/// IsHTMLDDA objects (CORE-24, Host.swift) are "undefined".
nonisolated func justTypeofKind(_ h: JustHeapPtr, _ v: JustValue) -> JustTypeof {
    switch v.tag {
    case JustValue.tagBool: return .boolean
    case JustValue.tagMisc: return v.isNull ? .object : .undefined     // undefined / TDZ marker
    case JustValue.tagObj:
        if justIsHTMLDDA(v.objPtr) { return .undefined }                   // IsHTMLDDA (CORE-24): before callable
        return justIsCallable(h, v) ? .function : .object
    case JustValue.tagString: return .string
    case JustValue.tagBigInt: return .bigint
    case JustValue.tagSymbol: return .symbol
    default: return .number                                             // tagInt and every double
    }
}
