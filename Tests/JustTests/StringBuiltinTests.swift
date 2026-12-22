// StringBuiltinTests — BLT-18: the String family through the runtime API (natives called with justCall /
// justConstruct, since the compilers do not take string literals before PARSE-16).
//
// Golden/string.jsc.txt is generated from the system JavaScriptCore by Tools/blt18/capture.sh (never by hand):
// ~13k (target, this, args) -> result lines over String.prototype / String statics / String() / new String().
// Each line is replayed here and must agree on the value (bit-exact numbers, unit-exact strings) or on the thrown
// error's name and JSC text. The String exotic object (index / length own properties, key order, define / delete
// refusals) is checked separately against facts captured from jsc in the comments.

import XCTest
@testable import Just

final class StringBuiltinTests: XCTestCase {
    private var h: JustHeapPtr!
    override func setUp() { var o = JustOptions(); h = withUnsafePointer(to: &o) { justHeapCreate($0) } }
    override func tearDown() { justHeapDestroy(h); h = nil }

    // MARK: token codec (Tools/blt18/gen.js)

    private func units(_ hex: Substring) -> [UInt16] {
        var r: [UInt16] = []; var i = hex.startIndex
        while i < hex.endIndex { let j = hex.index(i, offsetBy: 4); r.append(UInt16(hex[i..<j], radix: 16)!); i = j }
        return r
    }
    private func str(_ u: [UInt16]) -> JustValue {
        u.withUnsafeBufferPointer { justNewStringUTF16(h, $0.baseAddress ?? UnsafePointer(bitPattern: 2)!, $0.count) }
    }
    private func value(_ t: Substring) -> JustValue {
        switch t.first! {
        case "u": return .undefined
        case "N": return .null
        case "T": return .trueValue
        case "F": return .falseValue
        case "n": return justNumber(Double(bitPattern: UInt64(t.dropFirst(), radix: 16)!))
        case "s": return str(units(t.dropFirst()))
        case "w":
            let s = str(units(t.dropFirst()))
            defer { justFree(h, s) }
            return justToObject(h, s)
        default: fatalError("token \(t)")
        }
    }
    private func token(_ v: JustValue) -> String {
        if v.isUndefined { return "u" }
        if v.isNull { return "N" }
        if v.isBool { return v.boolValue ? "T" : "F" }
        if v.isNumber {
            let d = v.number
            let bits = d.isNaN ? Double.nan.bitPattern : d.bitPattern
            return "n" + String(format: "%016llx", bits)
        }
        if v.isString {
            let u = justStringCellUnits(v.strPtr)
            return "s" + (0..<u.count).map { String(format: "%04x", u[$0]) }.joined()
        }
        return "?"
    }
    private func swiftString(_ v: JustValue) -> String {
        let u = justStringCellUnits(v.strPtr)
        return String(decoding: (0..<u.count).map { u[$0] }, as: UTF16.self)
    }

    private func fn(_ holder: JustIntrinsic, _ name: String) -> JustValue {
        justGet(h, justIntrinsic(h, holder).objPtr, justAtom(h, name))
    }

    /// Runs one corpus line; returns the result in the corpus' notation.
    private func run(_ target: String, _ this: JustValue, _ args: [JustValue]) -> String {
        var argv = args
        let r: JustValue
        switch target {
        case "call":
            r = argv.withUnsafeBufferPointer { justCall(h, justIntrinsic(h, .stringCtor), .undefined, $0.baseAddress, $0.count) }
        case "new":
            let c = justIntrinsic(h, .stringCtor)
            let o = argv.withUnsafeBufferPointer { justConstruct(h, c, newTarget: c, $0.baseAddress, $0.count) }
            if o.isException { r = o; break }
            var keys = JustValueList(ptr: nil, count: 0, cap: 0)
            XCTAssertTrue(justOwnKeys(h, o.objPtr, .strings, &keys))
            let names = (0..<keys.count).map { swiftString(keys.ptr![$0]) }.joined(separator: ",")
            justListFree(h, &keys)
            let pu = justStringCellUnits(justStringWrapperValue(o.objPtr)!.strPtr)
            r = str(Array(("object:" + names + ":").utf16) + (0..<pu.count).map { pu[$0] })   // units: lone surrogates kept
            justFree(h, o)
        case "rawo":
            let o = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
            _ = justDefineValue(h, o.objPtr, JA.raw, justDupped(this), flags: JP.cwe)
            argv.insert(o, at: 0)
            let f = fn(.stringCtor, "raw"); defer { justFree(h, f) }
            r = argv.withUnsafeBufferPointer { justCall(h, f, .undefined, $0.baseAddress, $0.count) }
            justFree(h, o); argv.removeFirst()
        default:
            let f = fn(target.hasPrefix("p.") ? .stringProto : .stringCtor, String(target.dropFirst(2)))
            defer { justFree(h, f) }
            XCTAssertTrue(f.isObj, target)
            r = argv.withUnsafeBufferPointer { justCall(h, f, this, $0.baseAddress, $0.count) }
        }
        if r.isException {
            let t = justExceptionText(h)                   // "Name: message"
            if let c = t.range(of: ": ") { return "E" + t[..<c.lowerBound] + ":" + t[c.upperBound...] }
            return "E" + t
        }
        defer { justFree(h, r) }
        return token(r)
    }

    func testCorpusMatchesJSC() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/string.jsc.txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        var n = 0, bad: [String] = []
        let live0 = h.pointee.liveObjects
        for line in text.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count == 4 else { XCTFail("bad line \(line)"); continue }
            let this = value(f[1])
            let args = f[2].isEmpty ? [] : f[2].split(separator: " ").map { value($0) }
            let got = run(String(f[0]), this, args)
            justFree(h, this); args.forEach { justFree(h, $0) }
            if got != String(f[3]) { bad.append("\(line)\n    got \(got)") }
            n += 1
        }
        XCTAssertEqual(h.pointee.liveObjects, live0, "objects leaked by the corpus")
        XCTAssertEqual(bad.count, 0, bad.prefix(30).joined(separator: "\n"))
        XCTAssertGreaterThan(n, 13000)
        print("StringBuiltinTests: \(n) jsc lines, \(bad.count) mismatches")
    }

    // MARK: error texts are the captured ones (Scripts/just_jsc_probes.js)

    func testErrorTextsAreCaptured() {
        func captured(_ id: String) -> String { jscCapturedTexts.first { $0.id == id }!.text }
        XCTAssertEqual(run("p.concat", .null, []), "ETypeError:" + captured("tmpl.stringThisNull"))
        XCTAssertEqual(run("p.padStart", .undefined, []), "ETypeError:" + captured("tmpl.stringThisNullPad"))
        XCTAssertEqual(run("p.trim", .null, []), "ETypeError:" + captured("rt.stringGenericThis"))
        let rv = justNewStringASCII(h, "abc"); defer { justFree(h, rv) }
        XCTAssertEqual(run("p.repeat", rv, [justNumber(2147483648)]), "ERangeError:" + captured("rt.stringRepeatHuge"))
        // IsRegExp through @@match on a plain object
        let o = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto)); defer { justFree(h, o) }
        _ = justDefineValue(h, o.objPtr, JA.symMatch, .trueValue, flags: JP.cwe)
        let a = justNewStringASCII(h, "a"); defer { justFree(h, a) }
        XCTAssertEqual(run("p.startsWith", a, [o]), "ETypeError:" + captured("tmpl.stringRegExpArg"))
        XCTAssertEqual(run("c.raw", .undefined, [justNewObjectValue(h, proto: nil)]).hasSuffix(captured("rt.stringRawRaw")), true)
    }

    // MARK: String exotic object (ES 10.4.3)

    private func wrapper(_ s: StaticString) -> JustValue {
        let p = justNewStringASCII(h, s); defer { justFree(h, p) }
        let c = justIntrinsic(h, .stringCtor)
        var a = p
        return withUnsafePointer(to: &a) { justConstruct(h, c, newTarget: c, $0, 1) }
    }
    private func keys(_ o: JustValue) -> [String] {
        var l = JustValueList(ptr: nil, count: 0, cap: 0); defer { justListFree(h, &l) }
        XCTAssertTrue(justOwnKeys(h, o.objPtr, [.strings, .symbols], &l))
        return (0..<l.count).map { l.ptr![$0].isString ? swiftString(l.ptr![$0]) : "@sym" }
    }

    func testExoticKeysAndOrder() {
        // jsc: Reflect.ownKeys(Object.assign(new String('ab'),{5:1,x:2,1.5:3})) => 0,1,5,length,x,1.5
        let w = wrapper("ab"); defer { justFree(h, w) }
        for (k, v) in [("5", 1), ("x", 2), ("1.5", 3)] {
            XCTAssertEqual(justSet(h, w.objPtr, justAtom(h, k), .int(Int32(v))), 1)
        }
        XCTAssertEqual(keys(w), ["0", "1", "5", "length", "x", "1.5"])
        // ToObject wrappers (no `length` in the shape) report the same order
        let p = justNewStringASCII(h, "xyz"); defer { justFree(h, p) }
        let t = justToObject(h, p); defer { justFree(h, t) }
        XCTAssertEqual(keys(t), ["0", "1", "2", "length"])
        XCTAssertEqual(justSet(h, t.objPtr, justAtom(h, "q"), .int(1)), 1)
        XCTAssertEqual(keys(t), ["0", "1", "2", "length", "q"])
    }

    func testExoticDescriptorsAndRefusals() {
        let w = wrapper("ab"); defer { justFree(h, w) }
        var d = JustPropDesc()
        XCTAssertEqual(justGetOwn(h, w.objPtr, justIndexAtom(h, 1), &d), 1)
        XCTAssertEqual(swiftString(d.value), "b")
        XCTAssertEqual(d.flags & JP.cwe, JP.enumerable)                  // {W: false, E: true, C: false}
        justFreePropDesc(h, &d)
        XCTAssertEqual(justGetOwn(h, w.objPtr, JA.length, &d), 1)
        XCTAssertEqual(d.value.bits, JustValue.int(2).bits); XCTAssertEqual(d.flags & JP.cwe, 0)
        justFreePropDesc(h, &d)
        XCTAssertEqual(justGetOwn(h, w.objPtr, justIndexAtom(h, 2), nil), 0)
        // sloppy writes / deletes refuse quietly, strict ones throw jsc's texts
        XCTAssertEqual(justSet(h, w.objPtr, justIndexAtom(h, 0), justNewStringASCII(h, "z"), flags: 0), 0)
        XCTAssertEqual(justSet(h, w.objPtr, JA.length, .int(5), flags: 0), 0)
        XCTAssertEqual(justDelete(h, w.objPtr, justIndexAtom(h, 0)), 0)
        XCTAssertEqual(justDelete(h, w.objPtr, JA.length, flags: JP.throwFlag), -1)
        XCTAssertEqual(justExceptionText(h), "TypeError: Unable to delete property.")      // jsc: delete new String('ab').length
        XCTAssertEqual(justSet(h, w.objPtr, justIndexAtom(h, 0), justNewStringASCII(h, "z"), flags: JP.throwFlag), -1)
        XCTAssertEqual(justExceptionText(h), "TypeError: Attempted to assign to readonly property.")
        // a compatible redefinition of an index succeeds; an incompatible one does not
        var same = JustPropDesc(value: justNewStringASCII(h, "a"), getter: .undefined, setter: .undefined, flags: JP.hasValue)
        XCTAssertEqual(justDefine(h, w.objPtr, justIndexAtom(h, 0), &same, flags: 0), 1)
        justFreePropDesc(h, &same)
        var other = JustPropDesc(value: justNewStringASCII(h, "q"), getter: .undefined, setter: .undefined, flags: JP.hasValue)
        XCTAssertEqual(justDefine(h, w.objPtr, justIndexAtom(h, 0), &other, flags: 0), 0)
        justFreePropDesc(h, &other)
        // index reads through [[Get]], and out-of-range indices are ordinary properties
        let v = justGetIndex(h, w.objPtr, 1); XCTAssertEqual(swiftString(v), "b"); justFree(h, v)
        XCTAssertEqual(justSetIndex(h, w.objPtr, 7, .int(9)), 1)
        XCTAssertEqual(keys(w), ["0", "1", "7", "length"])
    }

    func testPrototypeIsAnEmptyStringObject() {
        let p = justIntrinsic(h, .stringProto)
        XCTAssertEqual(p.objPtr.pointee.classID, JustClass.string.rawValue)
        XCTAssertEqual(keys(p).first, "length")
        let f = fn(.stringProto, "toString"); defer { justFree(h, f) }
        let r = justCall(h, f, p, nil, 0); defer { justFree(h, r) }
        XCTAssertEqual(token(r), "s")
    }

    func testRepeatAndPadBuildFlatCells() {
        let s = justNewStringASCII(h, "ab"); defer { justFree(h, s) }
        let f = fn(.stringProto, "repeat"); defer { justFree(h, f) }
        let r = justCall1(h, f, s, .int(1000)); defer { justFree(h, r) }
        XCTAssertEqual(justStringLength(r), 2000)
        XCTAssertFalse(justStringIsRope(r))
        let u = justStringCellUnits(r.strPtr)
        XCTAssertNotNil(u.latin1)
        XCTAssertEqual(u[1998], 0x61); XCTAssertEqual(u[1999], 0x62)
    }
}
