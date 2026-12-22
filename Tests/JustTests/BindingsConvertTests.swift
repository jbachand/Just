// BindingsConvertTests — DOM-14: the WebIDL conversion helpers of Sources/Just/Bindings/RuntimeConvert*.swift.
// Golden/bindings.convert.jsc.txt is the system jsc's answer for each rule expressed through an ES operation with the
// same algorithm (typed-array stores = integer wrap, Uint8ClampedArray = [Clamp] octet, BigInt.asIntN/asUintN = 64-bit
// wrap, Math.fround, String, toWellFormed; Tools/just-idl/Emitter/Tests/convert_golden.sh). [EnforceRange] and the
// binding error texts have no ES twin: they are checked against Golden/bindings.webkit.txt (the WKWebView probe).

import XCTest
import Foundation
@testable import Just

final class BindingsConvertTests: XCTestCase {
    private var rt: JustRuntime!
    private var h: JustHeapPtr { rt.heap }
    override func setUp() { rt = JustRuntime() }
    override func tearDown() { rt.teardown(); rt = nil }

    private func golden(_ name: String) -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/\(name)")
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
    private func num(_ s: String) -> JustValue {
        switch s {
        case "NaN": return justNumber(.nan)
        case "Infinity": return justNumber(.infinity)
        case "-Infinity": return justNumber(-.infinity)
        case "-0": return justNumber(-0.0)
        default: return justNumber(Double(s)!)
        }
    }
    private func show(_ d: Double) -> String {
        if d.isNaN { return "NaN" }
        if d.isInfinite { return d < 0 ? "-Infinity" : "Infinity" }
        if d == 0 { return d.sign == .minus ? "-0" : "0" }
        return justNumberToString(d)
    }
    private func message() -> String {
        let e = justTakeException(h); defer { justFree(h, e) }
        let m = justGet(h, e.objPtr, JA.message); defer { justFree(h, m) }
        return justToSwiftString(h, m) ?? "?"
    }
    private func units(_ s: String) -> [UInt16] { s.isEmpty ? [] : s.split(separator: " ").map { UInt16($0, radix: 16)! } }
    private func unitsOf(_ v: JustValue) -> [UInt16] { Array((justToSwiftString(h, v) ?? "").utf16) }

    func testIntegerFloatAndStringRulesMatchJSC() {
        let lines = golden("bindings.convert.jsc.txt").split(separator: "\n")
        XCTAssertGreaterThan(lines.count, 400)
        var checked = 0
        for line in lines {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 3 else { continue }
            let (kind, input, want) = (f[0], f[1], f[2])
            var got = "?"
            switch kind {
            case "byte": got = justIDLToByte(h, num(input)).map { String($0) } ?? "!"
            case "octet": got = justIDLToOctet(h, num(input)).map { String($0) } ?? "!"
            case "octetClamp": got = justIDLToOctet(h, num(input), .clamp).map { String($0) } ?? "!"
            case "short": got = justIDLToShort(h, num(input)).map { String($0) } ?? "!"
            case "ushort": got = justIDLToUnsignedShort(h, num(input)).map { String($0) } ?? "!"
            case "long": got = justIDLToLong(h, num(input)).map { String($0) } ?? "!"
            case "ulong": got = justIDLToUnsignedLong(h, num(input)).map { String($0) } ?? "!"
            case "longlong": got = justIDLToLongLong(h, num(input)).map { String($0) } ?? "!"
            case "ulonglong": got = justIDLToUnsignedLongLong(h, num(input)).map { String($0) } ?? "!"
            case "float": got = justIDLToFloat(h, num(input), restricted: false).map { show(Double($0)) } ?? "!"
            case "usv":
                let u = units(input)
                let s = u.withUnsafeBufferPointer { justNewStringUTF16(h, $0.baseAddress ?? UnsafePointer(bitPattern: 2)!, u.count) }
                let r = justIDLToUSVString(h, s); justFree(h, s)
                got = unitsOf(r).map { String($0, radix: 16) }.joined(separator: " "); justFree(h, r)
            case "domstring":
                let v: JustValue
                switch input {
                case "true": v = .bool(true)
                case "null": v = .null
                case "undefined": v = .undefined
                default: v = num(input)
                }
                let r = justIDLToDOMString(h, v); got = justToSwiftString(h, r) ?? "?"; justFree(h, r)
            default: continue
            }
            XCTAssertEqual(got, want, "\(kind)(\(input))")
            checked += 1
        }
        XCTAssertEqual(checked, lines.count)
    }

    /// [EnforceRange]: WebKit's texts (AbortSignal.timeout = unsigned long long, getImageData = long).
    func testEnforceRange() {
        let cases: [(Double, String)] = [(-1, "Value -1 is outside the range [0, 9007199254740991]"),
                                         (.nan, "Value NaN is outside the range [0, 9007199254740991]"),
                                         (1e300, "Value 1e+300 is outside the range [0, 9007199254740991]"),
                                         (.infinity, "Value Infinity is outside the range [0, 9007199254740991]"),
                                         (9007199254740992, "Value 9007199254740992 is outside the range [0, 9007199254740991]")]
        let webkit = golden("bindings.webkit.txt")
        for (x, text) in cases {
            XCTAssertNil(justIDLToUnsignedLongLong(h, justNumber(x), .enforce))
            XCTAssertEqual(message(), text)
            XCTAssertTrue(webkit.contains(text), "not in the WebKit capture: \(text)")
        }
        XCTAssertEqual(justIDLToUnsignedLongLong(h, justNumber(12.9), .enforce), 12)          // truncates first
        XCTAssertEqual(justIDLToUnsignedLongLong(h, justNumber(-0.5), .enforce), 0)
        XCTAssertNil(justIDLToLong(h, justNumber(.nan), .enforce))
        XCTAssertEqual(message(), "Value NaN is outside the range [-2147483648, 2147483647]")
        XCTAssertEqual(justIDLToLong(h, justNumber(-2147483648), .enforce), Int32.min)
        XCTAssertNil(justIDLToOctet(h, justNumber(256), .enforce))
        XCTAssertEqual(message(), "Value 256 is outside the range [0, 255]")
    }

    func testRestrictedDoubleAndToNumberThrows() {
        XCTAssertEqual(justIDLToDouble(h, justNumber(1.25), restricted: true), 1.25)
        XCTAssertNil(justIDLToDouble(h, justNumber(.nan), restricted: true))
        XCTAssertEqual(message(), "The provided value is non-finite")
        XCTAssertTrue(golden("bindings.webkit.txt").contains("The provided value is non-finite"))
        XCTAssertNotNil(justIDLToDouble(h, justNumber(.nan), restricted: false))
        let s = justNewString(h, " 42 ")
        XCTAssertEqual(justIDLToLong(h, s), 42); justFree(h, s)
        let sym = justNewSymbol(h, description: .undefined, kind: 0)
        XCTAssertNil(justIDLToLong(h, sym))
        XCTAssertEqual(message(), "Cannot convert a symbol to a number")
        XCTAssertTrue(justIDLToDOMString(h, sym).isException)
        XCTAssertEqual(message(), "Cannot convert a symbol to a string")
        justFree(h, sym)
    }

    func testNullableNullToEmptyAndBoolean() {
        let e = justIDLToDOMStringNullEmpty(h, .null)
        XCTAssertEqual(justToSwiftString(h, e), ""); justFree(h, e)
        let n = justIDLToDOMString(h, .null)
        XCTAssertEqual(justToSwiftString(h, n), "null"); justFree(h, n)
        XCTAssertFalse(justIDLToBoolean(justNumber(.nan)))
        XCTAssertTrue(justIDLToBoolean(justNewString(h, "0")))
        XCTAssertFalse(justIDLToBoolean(.int(0)))
        // Nullable T? (generated code): undefined and null map to nil before the inner conversion runs.
        for v in [JustValue.undefined, .null] { XCTAssertTrue(v.isUndefinedOrNull) }
    }

    func testBindingErrorTextsAreWebKits() {
        let webkit = golden("bindings.webkit.txt")
        XCTAssertGreaterThan(webkit.count, 0)
        let texts = ["Can only call Node.appendChild on instances of Node", "The Node.nodeName getter can only be used on instances of Node",
                     "The Node.textContent setter can only be used on instances of Node", "Not enough arguments",
                     "Argument 1 ('node') to Node.appendChild must be an instance of Node", "Illegal constructor",
                     "Constructor requires 'new' operator", "Type error", "Value is not a sequence",
                     "must be a function", "must be an object", "must be one of: ", "is required and must be an instance of",
                     "Cannot call next() on a non-Iterator object", "The Document.body attribute must be an instance of HTMLElement"]
        for t in texts { XCTAssertTrue(webkit.contains(t), "missing from the WebKit capture: \(t)") }
    }
}
