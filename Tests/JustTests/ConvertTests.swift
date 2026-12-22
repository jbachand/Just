// ConvertTests — CORE-10: ToPrimitive / ToNumber / ToNumeric / ToString / ToPropertyKey / ToObject, loose equality,
// relational comparison, SpeciesConstructor, OrdinaryHasInstance / instanceof.
//
// The differential corpus Golden/convert.jsc.txt is generated from the system JavaScriptCore by Tools/core10/gen.js
// (never by hand): ~76k lines of op / token / token / expected / call-log, over a primitive matrix (numbers, strings,
// BigInts, symbols), 200+ null-prototype objects whose valueOf / toString / @@toPrimitive return, throw or are
// absent, and random doubles and numeric strings. Each line is replayed against the Just conversions and must agree
// on the value, the thrown error's name and JSC text, and the order of the user-visible calls.

import XCTest
@testable import Just

private nonisolated(unsafe) var c10Log: [UInt8] = []

final class ConvertTests: XCTestCase {
    private var h: JustHeapPtr!
    override func setUp() { var o = JustOptions(); h = withUnsafePointer(to: &o) { justHeapCreate($0) } }
    override func tearDown() { justHeapDestroy(h); h = nil }

    // MARK: native method used by the corpus objects. data: [kind, primitive, log char]; kind 0 prim, 1 throw, 2 object.
    private static let method: JustNativeFn = { hp, _, argv, argc, callee in
        let h = justHeap(hp)
        c10Log.append(UInt8(truncatingIfNeeded: justData(callee, 2).pointee.int32))
        if justMagic(callee) == 1, let s = Optional(justArg(argv, argc, 0)), s.isString {      // @@toPrimitive logs the hint
            c10Log.append(justStringCellUnits(s.strPtr)[0] == 0x64 ? 0x64 : UInt8(truncatingIfNeeded: justStringCellUnits(s.strPtr)[0]))
        }
        switch justData(callee, 0).pointee.int32 {
        case 1: return justThrow(h, .typeError, "boom").bits
        case 2: return justNewObjectValue(h, proto: nil).bits
        default: return justDupped(justData(callee, 1).pointee).bits
        }
    }

    // MARK: token codec
    private func unhex(_ s: Substring, width: Int) -> [UInt64] {
        var r: [UInt64] = []; var i = s.startIndex
        while i < s.endIndex { let j = s.index(i, offsetBy: width); r.append(UInt64(s[i..<j], radix: 16)!); i = j }
        return r
    }
    private func prim(_ t: Substring, _ syms: inout [String: JustValue]) -> JustValue {
        switch t.first! {
        case "u": return .undefined
        case "N": return .null
        case "T": return .trueValue
        case "F": return .falseValue
        case "n": return .double(Double(bitPattern: UInt64(t.dropFirst(), radix: 16)!))
        case "s":
            let u = unhex(t.dropFirst(), width: 4).map { UInt16($0) }
            return u.withUnsafeBufferPointer { justNewStringUTF16(h, $0.baseAddress ?? UnsafePointer(bitPattern: 2)!, $0.count) }
        case "g":
            let digits = Array(t.dropFirst().utf8)
            let neg = digits.first == 0x2D
            let body = neg ? Array(digits.dropFirst()) : digits
            return body.withUnsafeBufferPointer { justBigIntParseDigits(h, $0.baseAddress!, $0.count, radix: 10, negative: neg) }
        case "y":
            let k = String(t)
            if let s = syms[k] { return justDupped(s) }
            let s = justNewSymbol(h, description: justNewStringASCII(h, "d"))
            syms[k] = justDupped(s)
            return s
        default: fatalError("token \(t)")
        }
    }
    private func slot(_ spec: Substring, _ name: JustAtom, log: UInt8, hint: Bool, _ o: UnsafeMutablePointer<JustObject>,
                      key: JustAtom, _ syms: inout [String: JustValue]) {
        if spec == "-" { return }
        if spec == "1" { _ = justDefineValue(h, o, key, .int(1), flags: JP.wc); return }
        var data: [JustValue] = [.int(spec == "X" ? 1 : spec == "O" ? 2 : 0), .undefined, .int(Int32(log))]
        if spec.first == "p" { data[1] = prim(spec.dropFirst(), &syms) }
        let f = data.withUnsafeBufferPointer { justNewNative(h, Self.method, name: name, length: 0, magic: hint ? 1 : 0, data: $0.baseAddress, nData: 3) }
        _ = justDefineValue(h, o, key, f, flags: JP.wc)
    }
    private func value(_ t: Substring, _ syms: inout [String: JustValue]) -> JustValue {
        guard t.first == "o" else { return prim(t, &syms) }
        let parts = t.dropFirst(2).dropLast().split(separator: ";", omittingEmptySubsequences: false)
        let o = justNewObject(h, proto: nil)
        slot(parts[0], JA.valueOf, log: 0x76, hint: false, o, key: JA.valueOf, &syms)
        slot(parts[1], JA.toStringAtom, log: 0x74, hint: false, o, key: JA.toStringAtom, &syms)
        slot(parts[2], JA.symToPrimitive, log: 0x70, hint: true, o, key: JA.symToPrimitive, &syms)
        return .obj(o)
    }
    private func hex(_ x: UInt64, _ w: Int) -> String { let s = String(x, radix: 16); return String(repeating: "0", count: w - s.count) + s + "" }
    /// Encodes a result the way gen.js does; consumes nothing.
    private func enc(_ v: JustValue) -> String {
        if v.isUndefined { return "u" }
        if v.isNull { return "N" }
        if v.isBool { return v.boolValue ? "T" : "F" }
        if v.isNumber { let d = v.number; return "n" + hex(d.isNaN ? 0x7ff8_0000_0000_0000 : d.bitPattern, 16) }
        if v.isString {
            let u = justStringCellUnits(v.strPtr)
            var s = "s"; for i in 0..<u.count { s += hex(UInt64(u[i]), 4) }
            return s
        }
        if v.isBigInt { let s = justBigIntToString(h, v, radix: 10); defer { justFree(h, s) }; return "g" + justStringCellToSwift(s.strPtr) }
        if v.isSymbol { return "y" }
        return "o"
    }
    private func errorText() -> String {
        let e = justTakeException(h); defer { justFree(h, e) }
        guard e.isObj else { return "E:?:?" }
        let m = justGet(h, e.objPtr, JA.message); defer { justFree(h, m) }
        let t = justErrorType(e).map { justErrorTypeName($0) } ?? "?"
        return "E:\(t):\(justStringCellToSwift(m.strPtr))"
    }
    private func bool(_ r: Int32) -> String { r == -1 ? errorText() : (r == 1 ? "T" : "F") }

    private func run(_ op: Substring, _ a: JustValue, _ b: JustValue) -> String {
        switch op {
        case "num":
            guard let d = justToNumber(h, a) else { return errorText() }
            return enc(.double(d))
        case "str":
            let s = justToString(h, a)
            if s.isException { return errorText() }
            defer { justFree(h, s) }
            return enc(s)
        case "neg":
            let n = justToNumeric(h, a)
            if n.isException { return errorText() }
            if n.isBigInt { let r = justBigIntNeg(h, n); justFree(h, n); defer { justFree(h, r) }; return enc(r) }
            return enc(.double(-n.number))
        case "key":
            let k = justToPropertyKey(h, a)
            if k == JA.null && justHasException(h) { return errorText() }
            let v = justAtomToValue(h, k); defer { justFree(h, v) }
            return enc(v)
        case "eq": return bool(justLooseEquals(h, a, b))
        case "ne": let r = justLooseEquals(h, a, b); return r == -1 ? errorText() : (r == 1 ? "F" : "T")
        case "lt": let r = justLessThan(h, a, b, leftFirst: true); return r == -1 ? errorText() : (r == 1 ? "T" : "F")
        case "gt": let r = justLessThan(h, b, a, leftFirst: false); return r == -1 ? errorText() : (r == 1 ? "T" : "F")
        case "le": let r = justLessThan(h, b, a, leftFirst: false); return r == -1 ? errorText() : (r == 0 ? "T" : "F")
        case "ge": let r = justLessThan(h, a, b, leftFirst: true); return r == -1 ? errorText() : (r == 0 ? "T" : "F")
        default: fatalError("op \(op)")
        }
    }

    func testDifferentialCorpusAgainstJSC() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/convert.jsc.txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        let trace = ProcessInfo.processInfo.environment["C10_TRACE"] != nil
        var failures: [String] = [], n = 0, skipped = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            XCTAssertEqual(f.count, 5, "\(line)")
            if trace { FileHandle.standardError.write((String(line) + "\n").data(using: .utf8)!) }
            // Known JSC divergence from the spec (kept spec-correct, test262 order): `sym < obj` (source-left symbol) throws
            // before the object's ToPrimitive runs in JSC; the spec runs ToPrimitive(obj) first (observable calls).
            if f[1] == "y0", f[2].hasPrefix("o("), ["lt", "gt", "le", "ge"].contains(f[0]) { skipped += 1; continue }
            var syms: [String: JustValue] = [:]
            let a = value(f[1], &syms)
            let b = f[2].isEmpty ? JustValue.undefined : value(f[2], &syms)
            c10Log = []
            let got = run(f[0], a, b)
            let log = String(decoding: c10Log, as: UTF8.self)
            if got != String(f[3]) || log != String(f[4]) {
                failures.append("\(f[0]) \(f[1]) \(f[2]): got \(got)/\(log) want \(f[3])/\(f[4])")
            }
            justFree(h, a); justFree(h, b)
            for (_, s) in syms { justFree(h, s) }
            n += 1
        }
        XCTAssertGreaterThan(n, 70000)
        XCTAssertEqual(skipped, 896)
        XCTAssertTrue(failures.isEmpty, "\(failures.count) of \(n) differ:\n" + failures.prefix(Int(ProcessInfo.processInfo.environment["C10_MAX"] ?? "25") ?? 25).joined(separator: "\n"))
    }

    // MARK: hand-written cases for the pieces the corpus does not reach (jsc-probed texts)

    private func fn() -> JustValue {
        justNewNative(h, { _, _, _, _, _ in JustValue.undefined.bits }, name: JA.constructor, length: 0)
    }
    func testToObjectWrappersAndErrors() {
        for (v, cls): (JustValue, JustClass) in [(.int(1), .number), (.double(1.5), .number), (.trueValue, .boolean),
                                                 (justNewStringASCII(h, "x"), .string)] {
            let o = justToObject(h, v)
            XCTAssertTrue(o.isObj)
            XCTAssertEqual(o.objPtr.pointee.classID, cls.rawValue)
            XCTAssertTrue(justSameValue(justBoxedValue(o.objPtr), v))
            justFree(h, o); justFree(h, v)
        }
        let o = justToObject(h, .undefined)
        XCTAssertTrue(o.isException)
        _ = justTakeException(h)
        let n = justToObject(h, .null); XCTAssertTrue(n.isException); _ = justTakeException(h)
        let obj = justNewObjectValue(h, proto: nil)
        let same = justToObject(h, obj)
        XCTAssertEqual(same.bits, obj.bits)
        justFree(h, same); justFree(h, obj)
    }
    func testToIndexLengthIntegerOrInfinity() {
        XCTAssertEqual(justToIndex(h, .undefined), 0)
        XCTAssertEqual(justToIndex(h, .double(3.9)), 3)
        XCTAssertNil(justToIndex(h, .int(-1))); _ = justTakeException(h)
        XCTAssertNil(justToIndex(h, .double(9007199254740992))); _ = justTakeException(h)
        XCTAssertEqual(justToLength(h, .double(-5)), 0)
        XCTAssertEqual(justToLength(h, .double(.infinity)), 9007199254740991)
        XCTAssertEqual(justToLength(h, .double(.nan)), 0)
        XCTAssertEqual(justToIntegerOrInfinity(h, .double(-0.5)), 0)
        XCTAssertEqual(justToIntegerOrInfinity(h, .double(-.infinity)), -.infinity)
        let s = justNewStringASCII(h, " 0x10 ")
        XCTAssertEqual(justToIntegerOrInfinity(h, s), 16); justFree(h, s)
        XCTAssertEqual(justRelativeIndex(h, .int(-2), length: 5, default: 9), 3)
        XCTAssertEqual(justRelativeIndex(h, .undefined, length: 5, default: 9), 9)
        XCTAssertEqual(justRelativeIndex(h, .double(.infinity), length: 5, default: 9), 5)
        XCTAssertEqual(justToInt32(h, .double(4294967297)), 1)
        XCTAssertEqual(justToUint32(h, .int(-1)), 4294967295)
    }
    func testNumberToStringUsesDtoa() {
        for (d, want) in [(0.1, "0.1"), (-0.0, "0"), (1e21, "1e+21"), (123456789012345680000.0, "123456789012345680000"),
                          (1e-7, "1e-7"), (5e-324, "5e-324"), (-1.5, "-1.5"), (.nan, "NaN"), (-.infinity, "-Infinity")] {
            XCTAssertEqual(justNumberToString(d), want)
            let s = justToString(h, .double(d)); XCTAssertEqual(justStringCellToSwift(s.strPtr), want); justFree(h, s)
        }
    }
    func testBigIntToStringAndEquality() {
        let b = justNewBigInt(h, -123)
        let s = justToString(h, b); XCTAssertEqual(justStringCellToSwift(s.strPtr), "-123"); justFree(h, s)
        let t = justNewStringASCII(h, " -123 ")
        XCTAssertEqual(justLooseEquals(h, b, t), 1)
        XCTAssertEqual(justLooseEquals(h, t, b), 1)
        XCTAssertEqual(justLooseEquals(h, b, .double(-123)), 1)
        XCTAssertEqual(justLooseEquals(h, .double(-123.5), b), 0)
        XCTAssertEqual(justLooseEquals(h, b, .double(.nan)), 0)
        XCTAssertEqual(justLooseEquals(h, justNewBigInt(h, 1), .trueValue), 1)
        justFree(h, b); justFree(h, t)
    }
    func testInstanceOfAndOrdinaryHasInstance() {
        let C = fn(), proto = justNewObjectValue(h, proto: nil)
        _ = justDefineValue(h, C.objPtr, JA.prototype, justDupped(proto), flags: JP.writable)
        let inst = justNewObjectValue(h, proto: proto.objPtr)
        let other = justNewObjectValue(h, proto: nil)
        XCTAssertEqual(justOrdinaryHasInstance(h, C, inst), 1)
        XCTAssertEqual(justOrdinaryHasInstance(h, C, other), 0)
        XCTAssertEqual(justOrdinaryHasInstance(h, C, .int(3)), 0)
        XCTAssertEqual(justOrdinaryHasInstance(h, other, inst), 0)          // not callable
        XCTAssertEqual(justInstanceOf(h, inst, C), 1)
        // bound function: forwards to its target
        let B = justNewBoundFunction(h, target: justDupped(C), boundThis: .undefined, boundArgs: nil, 0)
        XCTAssertEqual(justOrdinaryHasInstance(h, B, inst), 1)
        // RHS not an object / not callable / invalid prototype: JSC texts
        XCTAssertEqual(justInstanceOf(h, inst, .int(3)), -1)
        XCTAssertEqual(errorText(), "E:TypeError:Right hand side of instanceof is not an object")
        XCTAssertEqual(justInstanceOf(h, inst, other), -1); _ = justTakeException(h)
        let D = fn(); _ = justDefineValue(h, D.objPtr, JA.prototype, .int(3), flags: JP.writable)
        XCTAssertEqual(justOrdinaryHasInstance(h, D, inst), -1)
        XCTAssertEqual(errorText(), "E:TypeError:instanceof called on an object with an invalid prototype property.")
        for v in [C, proto, inst, other, B, D] { justFree(h, v) }
    }
    func testSpeciesConstructor() {
        let dflt = justIntrinsic(h, .objectCtor)
        let o = justNewObjectValue(h, proto: nil)
        var r = justSpeciesConstructor(h, o, default: .objectCtor)                      // constructor undefined → default
        XCTAssertEqual(r.bits, dflt.bits); justFree(h, r)
        _ = justDefineValue(h, o.objPtr, JA.constructor, .int(3), flags: JP.wc)         // not an object → TypeError
        r = justSpeciesConstructor(h, o, default: .objectCtor)
        XCTAssertTrue(r.isException)
        XCTAssertEqual(errorText(), "E:TypeError:Species construction did not get a valid constructor")
        let C = justNewObjectValue(h, proto: nil)
        _ = justDefineValue(h, o.objPtr, JA.constructor, justDupped(C), flags: JP.wc)
        r = justSpeciesConstructor(h, o, default: .objectCtor)                          // species undefined → default
        XCTAssertEqual(r.bits, dflt.bits); justFree(h, r)
        let S = fn()
        _ = justDefineValue(h, C.objPtr, JA.symSpecies, justDupped(S), flags: JP.wc)    // not a constructor → TypeError
        r = justSpeciesConstructor(h, o, default: .objectCtor)
        XCTAssertTrue(r.isException); _ = justTakeException(h)
        _ = justDefineValue(h, C.objPtr, JA.symSpecies, .null, flags: JP.wc)            // null → default
        r = justSpeciesConstructor(h, o, default: .objectCtor)
        XCTAssertEqual(r.bits, dflt.bits); justFree(h, r)
        justFree(h, o); justFree(h, C); justFree(h, S)
    }
}
