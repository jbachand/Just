// DOM/IndexedDB/IDBKey.swift — BRG-15: IndexedDB keys (IDB 3.0 §2.5), key paths (§2.6) and key ranges (§2.9):
// the Swift key type the store and the backend use, "compare two keys", "convert a value to a key" (+ multiEntry),
// "convert a key to a value", key path validity / evaluation / injection, and "convert a value to a key range".
// Ported from the logic of JeffJS's IndexedDB glue (the app's JSScriptEngine.swift `__idbCmp` / `__idbValidKey` /
// `__idbExtractKey` / `__idbSetByKeyPath` / `__idbKeyInRange`), completed to the spec (binary keys, cycles, -0).

import Foundation

// MARK: - Keys

/// An IndexedDB key. Order: number < date < string < binary < array (IDB "compare two keys").
nonisolated public indirect enum JustIDBKey: Codable, Hashable, Sendable, Comparable, CustomStringConvertible {
    case number(Double)
    case date(Double)
    case string([UInt16])
    case binary([UInt8])
    case array([JustIDBKey])

    var typeRank: Int {
        switch self { case .number: return 0; case .date: return 1; case .string: return 2; case .binary: return 3; case .array: return 4 }
    }

    /// IDB "compare two keys": -1, 0, 1.
    public static func compare(_ a: JustIDBKey, _ b: JustIDBKey) -> Int {
        let ra = a.typeRank, rb = b.typeRank
        if ra != rb { return ra < rb ? -1 : 1 }
        switch (a, b) {
        case (.number(let x), .number(let y)), (.date(let x), .date(let y)):
            return x < y ? -1 : (x > y ? 1 : 0)
        case (.string(let x), .string(let y)):
            let n = min(x.count, y.count)
            for i in 0..<n where x[i] != y[i] { return x[i] < y[i] ? -1 : 1 }
            return x.count < y.count ? -1 : (x.count > y.count ? 1 : 0)
        case (.binary(let x), .binary(let y)):
            let n = min(x.count, y.count)
            for i in 0..<n where x[i] != y[i] { return x[i] < y[i] ? -1 : 1 }
            return x.count < y.count ? -1 : (x.count > y.count ? 1 : 0)
        case (.array(let x), .array(let y)):
            let n = min(x.count, y.count)
            for i in 0..<n { let c = compare(x[i], y[i]); if c != 0 { return c } }
            return x.count < y.count ? -1 : (x.count > y.count ? 1 : 0)
        default: return 0
        }
    }
    public static func < (a: JustIDBKey, b: JustIDBKey) -> Bool { compare(a, b) < 0 }
    public static func == (a: JustIDBKey, b: JustIDBKey) -> Bool { compare(a, b) == 0 }
    public func hash(into hasher: inout Hasher) {
        switch self {
        case .number(let d): hasher.combine(0); hasher.combine(d == 0 ? 0 : d)
        case .date(let d): hasher.combine(1); hasher.combine(d == 0 ? 0 : d)
        case .string(let u): hasher.combine(2); hasher.combine(u)
        case .binary(let b): hasher.combine(3); hasher.combine(b)
        case .array(let a): hasher.combine(4); hasher.combine(a)
        }
    }

    /// A short readable form (error texts: JeffJS's "Key already exists in object store: <key>").
    public var description: String {
        switch self {
        case .number(let d): return d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
        case .date(let d): return "Date(\(d == d.rounded() ? String(Int64(d)) : String(d)))"
        case .string(let u): return "\"" + String(decoding: u, as: UTF16.self) + "\""
        case .binary(let b): return "<\(b.count) bytes>"
        case .array(let a): return "[" + a.map { $0.description }.joined(separator: ",") + "]"
        }
    }
}

/// The result of converting a value to a key.
nonisolated enum JustIDBKeyResult {
    case key(JustIDBKey)
    case invalid
    case exception                                      // an exception is pending (a getter threw)
}

/// IDB "convert a value to a key" (`v` borrowed).
nonisolated func justIDBValueToKey(_ h: JustHeapPtr, _ v: JustValue) -> JustIDBKeyResult {
    var seen: [UInt] = []
    return justIDBValueToKey(h, v, &seen)
}

nonisolated private func justIDBValueToKey(_ h: JustHeapPtr, _ v: JustValue, _ seen: inout [UInt]) -> JustIDBKeyResult {
    if v.isNumber {
        let d = v.number
        return d.isNaN ? .invalid : .key(.number(d))
    }
    if v.isString {
        let u = justStringUnits(h, v)
        return .key(.string((0..<u.count).map { u[$0] }))
    }
    guard v.isObj else { return .invalid }
    let o = v.objPtr, c = o.pointee.classID
    if c == JustClass.date.rawValue {
        let t = justDateTime(o)
        return t.isNaN ? .invalid : .key(.date(t))
    }
    if c == JustClass.arrayBuffer.rawValue || justIsBufferView(v) {
        guard let b = justIDLBufferBytes(v) else { return .invalid }
        return .key(.binary([UInt8](b)))
    }
    if c == JustClass.array.rawValue {
        let k = UInt(bitPattern: o)
        if seen.contains(k) { return .invalid }
        seen.append(k)
        defer { seen.removeLast() }
        let len = justArrayGetLength(o)
        var keys: [JustIDBKey] = []
        keys.reserveCapacity(Int(len))
        var i: UInt32 = 0
        while i < len {
            let has = justHasOwn(h, o, justIndexAtom(h, i))
            if has < 0 { return .exception }
            if has == 0 { return .invalid }
            let e = justGetIndex(h, o, i)
            if e.isException { return .exception }
            let r = justIDBValueToKey(h, e, &seen)
            justFree(h, e)
            switch r {
            case .key(let k): keys.append(k)
            default: return r
            }
            i += 1
        }
        return .key(.array(keys))
    }
    return .invalid
}

/// IDB "convert a value to a multiEntry key": an array's valid, distinct member keys; else the value's key.
nonisolated func justIDBValueToMultiEntryKeys(_ h: JustHeapPtr, _ v: JustValue) -> [JustIDBKey]? {
    guard v.isObj, v.objPtr.pointee.classID == JustClass.array.rawValue else {
        if case .key(let k) = justIDBValueToKey(h, v) { return [k] }
        return nil
    }
    let o = v.objPtr
    var out: [JustIDBKey] = []
    var set = Set<JustIDBKey>()
    let len = justArrayGetLength(o)
    var i: UInt32 = 0
    while i < len {
        let e = justGetIndex(h, o, i)
        if e.isException { if let x = justTakeCatchableException(h) { justFree(h, x) }; return nil }
        var seen: [UInt] = [UInt(bitPattern: o)]
        if case .key(let k) = justIDBValueToKey(h, e, &seen), !set.contains(k) { set.insert(k); out.append(k) }
        justFree(h, e)
        i += 1
    }
    return out
}

/// IDB "convert a key to a value" (owned, current realm).
nonisolated func justIDBKeyToValue(_ h: JustHeapPtr, _ k: JustIDBKey) -> JustValue {
    switch k {
    case .number(let d): return justNumber(d)
    case .date(let t): return justNewDate(h, proto: justIntrinsicObject(h, .dateProto), time: t)
    case .string(let u):
        return u.withUnsafeBufferPointer { justNewStringUnitsNarrowing(h, $0.baseAddress ?? UnsafePointer(bitPattern: 2)!, $0.count) }
    case .binary(let b): return justFetchNewArrayBuffer(h, b)
    case .array(let a):
        var vals: [JustValue] = []
        for x in a {
            let v = justIDBKeyToValue(h, x)
            if v.isException { for y in vals { justFree(h, y) }; return v }
            vals.append(v)
        }
        return justFetchNewArray(h, vals)
    }
}

/// A key as a JS value or undefined when nil.
nonisolated func justIDBOptKeyToValue(_ h: JustHeapPtr, _ k: JustIDBKey?) -> JustValue {
    k.map { justIDBKeyToValue(h, $0) } ?? .undefined
}

// MARK: - Key paths

/// A key path: a string (possibly empty / dotted) or a list of strings.
nonisolated public enum JustIDBKeyPath: Codable, Hashable, Sendable {
    case string(String)
    case array([String])
}

/// ECMAScript IdentifierName (the subset the spec's key path grammar needs).
nonisolated private func justIDBIsIdentifier(_ s: Substring) -> Bool {
    guard let f = s.unicodeScalars.first else { return false }
    func start(_ c: Unicode.Scalar) -> Bool { c == "$" || c == "_" || c.properties.isIDStart }
    func part(_ c: Unicode.Scalar) -> Bool { c == "$" || c == "_" || c == "\u{200C}" || c == "\u{200D}" || c.properties.isIDContinue }
    if !start(f) { return false }
    return s.unicodeScalars.dropFirst().allSatisfy(part)
}

/// IDB "valid key path".
nonisolated func justIDBValidKeyPath(_ p: JustIDBKeyPath) -> Bool {
    switch p {
    case .string(let s):
        if s.isEmpty { return true }
        return s.split(separator: ".", omittingEmptySubsequences: false).allSatisfy(justIDBIsIdentifier)
    case .array(let a):
        return a.allSatisfy { justIDBValidKeyPath(.string($0)) }
    }
}

/// A key path from a (DOMString or sequence<DOMString>) union (tag 0 string, 1 list; -1 = null -> nil).
nonisolated func justIDBKeyPathFromUnion(_ h: JustHeapPtr, _ u: JustIDBUnionView) -> JustIDBKeyPath? {
    switch u.tag {
    case 0: return .string(justToSwiftString(h, u.value) ?? "")
    case 1: return .array(u.list.map { justToSwiftString(h, $0) ?? "" })
    default: return nil
    }
}

/// The parts of a union the key path / store-name code reads.
nonisolated struct JustIDBUnionView {
    var tag: Int
    var value: JustValue
    var list: [JustValue]
    init(_ u: JustIDLUnion) {
        tag = Int(u.tag); value = u.value
        list = (0..<u.list.count).map { u.list.ptr.unsafelyUnwrapped[$0] }
    }
}

/// The key path as a JS value (string, or a new array of strings), owned.
nonisolated func justIDBKeyPathToValue(_ h: JustHeapPtr, _ p: JustIDBKeyPath?) -> JustValue {
    switch p {
    case nil: return .null
    case .string(let s): return justNewString(h, s)
    case .array(let a): return justFetchNewArray(h, a.map { justNewString(h, $0) })
    }
}

/// The result of evaluating a key path.
nonisolated enum JustIDBEval {
    case value(JustValue)                               // owned
    case failure
    case exception
}

/// IDB "evaluate a key path on a value" (`v` borrowed; a clone, so own data properties only matter).
nonisolated func justIDBEvaluateKeyPath(_ h: JustHeapPtr, _ v: JustValue, _ p: JustIDBKeyPath) -> JustIDBEval {
    switch p {
    case .array(let parts):
        var vals: [JustValue] = []
        for s in parts {
            switch justIDBEvaluateKeyPath(h, v, .string(s)) {
            case .value(let x): vals.append(x)
            case .failure: for x in vals { justFree(h, x) }; return .failure
            case .exception: for x in vals { justFree(h, x) }; return .exception
            }
        }
        return .value(justFetchNewArray(h, vals))
    case .string(let s):
        var cur = justDupped(v)
        if s.isEmpty { return .value(cur) }
        for id in s.split(separator: ".", omittingEmptySubsequences: false) {
            let name = String(id)
            if cur.isString && name == "length" {
                let n = justStringLength(cur)
                justFree(h, cur); cur = .int(Int32(n)); continue
            }
            if cur.isObj && cur.objPtr.pointee.classID == JustClass.array.rawValue && name == "length" {
                let n = justArrayGetLength(cur.objPtr)
                justFree(h, cur); cur = justNumber(Double(n)); continue
            }
            guard cur.isObj else { justFree(h, cur); return .failure }
            let a = justAtom(h, name)
            let has = justHasOwn(h, cur.objPtr, a)
            if has < 0 { justFree(h, cur); return .exception }
            if has == 0 { justFree(h, cur); return .failure }
            let nx = justGet(h, cur.objPtr, a)
            justFree(h, cur)
            if nx.isException { return .exception }
            cur = nx
        }
        return .value(cur)
    }
}

/// IDB "extract a key from a value using a key path" (`v` borrowed): the key, nil = no value (failure), invalid.
nonisolated enum JustIDBExtract {
    case key(JustIDBKey)
    case noValue
    case invalid
    case exception
}

nonisolated func justIDBExtractKey(_ h: JustHeapPtr, _ v: JustValue, _ p: JustIDBKeyPath, multiEntry: Bool = false) -> JustIDBExtract {
    switch justIDBEvaluateKeyPath(h, v, p) {
    case .failure: return .noValue
    case .exception: return .exception
    case .value(let r):
        defer { justFree(h, r) }
        switch justIDBValueToKey(h, r) {
        case .key(let k): return .key(k)
        case .invalid: return .invalid
        case .exception: return .exception
        }
    }
}

/// The index keys of a record value for an index (`v` borrowed): [] = no entry.
nonisolated func justIDBIndexKeys(_ h: JustHeapPtr, _ v: JustValue, _ p: JustIDBKeyPath, multiEntry: Bool) -> [JustIDBKey] {
    switch justIDBEvaluateKeyPath(h, v, p) {
    case .failure: return []
    case .exception: if let x = justTakeCatchableException(h) { justFree(h, x) }; return []
    case .value(let r):
        defer { justFree(h, r) }
        if multiEntry, case .string = p { return justIDBValueToMultiEntryKeys(h, r) ?? [] }
        switch justIDBValueToKey(h, r) {
        case .key(let k): return [k]
        case .invalid: return []
        case .exception: if let x = justTakeCatchableException(h) { justFree(h, x) }; return []
        }
    }
}

/// IDB "check that a key could be injected into a value" (string key paths only).
nonisolated func justIDBCanInject(_ h: JustHeapPtr, _ v: JustValue, _ path: String) -> Bool {
    let ids = path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    var cur = justDupped(v)
    defer { justFree(h, cur) }
    for id in ids.dropLast() {
        guard cur.isObj else { return false }
        let a = justAtom(h, id)
        let has = justHasOwn(h, cur.objPtr, a)
        if has <= 0 { return has == 0 }
        let nx = justGet(h, cur.objPtr, a)
        if nx.isException { if let x = justTakeCatchableException(h) { justFree(h, x) }; return false }
        justFree(h, cur); cur = nx
    }
    return cur.isObj
}

/// IDB "inject a key into a value using a key path" (`v` borrowed; asserted injectable).
nonisolated func justIDBInjectKey(_ h: JustHeapPtr, _ v: JustValue, _ key: JustIDBKey, _ path: String) {
    let ids = path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    var cur = justDupped(v)
    defer { justFree(h, cur) }
    for id in ids.dropLast() {
        guard cur.isObj else { return }
        let a = justAtom(h, id)
        if justHasOwn(h, cur.objPtr, a) == 0 {
            let o = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
            _ = justDefineValue(h, cur.objPtr, a, justDupped(.obj(o)), flags: JP.cwe)
            justFree(h, cur); cur = .obj(o)
        } else {
            let nx = justGet(h, cur.objPtr, a)
            justFree(h, cur); cur = nx
        }
    }
    guard cur.isObj, let last = ids.last else { return }
    let kv = justIDBKeyToValue(h, key)
    if kv.isException { if let x = justTakeCatchableException(h) { justFree(h, x) }; return }
    _ = justDefineValue(h, cur.objPtr, justAtom(h, last), kv, flags: JP.cwe)
}

// MARK: - Key ranges

/// A key range (nil bound = unbounded).
nonisolated struct JustIDBRange {
    var lower: JustIDBKey?
    var upper: JustIDBKey?
    var lowerOpen = false
    var upperOpen = false

    static let all = JustIDBRange(lower: nil, upper: nil)
    static func only(_ k: JustIDBKey) -> JustIDBRange { JustIDBRange(lower: k, upper: k) }

    func contains(_ k: JustIDBKey) -> Bool {
        if let l = lower { let c = JustIDBKey.compare(k, l); if c < 0 || (c == 0 && lowerOpen) { return false } }
        if let u = upper { let c = JustIDBKey.compare(k, u); if c > 0 || (c == 0 && upperOpen) { return false } }
        return true
    }
    func belowLower(_ k: JustIDBKey) -> Bool {
        guard let l = lower else { return false }
        let c = JustIDBKey.compare(k, l)
        return c < 0 || (c == 0 && lowerOpen)
    }
    func aboveUpper(_ k: JustIDBKey) -> Bool {
        guard let u = upper else { return false }
        let c = JustIDBKey.compare(k, u)
        return c > 0 || (c == 0 && upperOpen)
    }
}
