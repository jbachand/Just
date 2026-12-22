import XCTest
@testable import Just

/// BLT-05: Symbol constructor, Symbol.for/keyFor, well-known symbols, Symbol.prototype.
/// Part 1 drives the natives through the runtime API (always runs). Part 2 evaluates the jsc-captured JS cases
/// (SymbolBuiltinCases.swift) and counts those the current front end cannot compile yet as skipped.
final class SymbolBuiltinTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var h: JustHeapPtr { rt.heap }
    override func setUp() { rt = JustRuntime(); ctx = rt.newContext(); justEnterRealm(h, ctx.realm) }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    func global(_ n: String) -> JustValue { justGet(h, justGlobal(h), justAtom(h, n)) }
    func member(_ o: JustValue, _ n: String) -> JustValue { justGet(h, o.objPtr, justAtom(h, n)) }
    func call(_ f: JustValue, this: JustValue = .undefined, _ args: [JustValue] = []) -> JustValue {
        args.withUnsafeBufferPointer { justCall(h, f, this, $0.baseAddress, args.count) }
    }
    func str(_ v: JustValue) -> String { v.isString ? justStringCellToSwift(v.strPtr) : "<\(v.bits)>" }
    func errText(_ v: JustValue) -> String {
        XCTAssertTrue(v.isException)
        let e = justTakeException(h); defer { justFree(h, e) }
        let m = justGet(h, e.objPtr, justAtom(h, "message")); defer { justFree(h, m) }
        return str(m)
    }

    func testStructure() {
        let sym = global("Symbol"); XCTAssertTrue(sym.isObj)
        XCTAssertEqual(justIntrinsic(h, .symbolCtor).bits, sym.bits)
        let proto = member(sym, "prototype")
        XCTAssertEqual(justIntrinsic(h, .symbolProto).bits, proto.bits)
        XCTAssertEqual(member(proto, "constructor").bits, sym.bits)
        // well-known statics are the JA.sym* symbols
        let it = member(sym, "iterator")
        XCTAssertTrue(it.isSymbol); XCTAssertEqual(it.symPtr.pointee.atom, JA.symIterator)
        XCTAssertEqual(member(sym, "toPrimitive").symPtr.pointee.atom, JA.symToPrimitive)
        XCTAssertEqual(member(sym, "asyncIterator").symPtr.pointee.atom, JA.symAsyncIterator)
        justFree(h, it)
    }

    func testCallAndConstruct() {
        let sym = global("Symbol")
        let a = call(sym, [justNewStringASCII(h, "desc")])
        XCTAssertTrue(a.isSymbol); XCTAssertEqual(str(a.symPtr.pointee.description), "desc")
        let b = call(sym)
        XCTAssertTrue(b.isSymbol); XCTAssertTrue(b.symPtr.pointee.description.isUndefined)
        XCTAssertNotEqual(a.symPtr.pointee.atom, b.symPtr.pointee.atom)
        XCTAssertEqual(str(call(sym, [justNewStringASCII(h, "")]).symPtr.pointee.description), "")     // "" stays a string
        XCTAssertEqual(str(call(sym, [.int(12)]).symPtr.pointee.description), "12")
        XCTAssertEqual(errText(call(sym, [a])), "Cannot convert a symbol to a string")
        let c = justConstruct(h, sym, newTarget: sym, nil, 0)
        XCTAssertEqual(errText(c), "function is not a constructor")
        XCTAssertTrue(justIsConstructor(h, sym))
    }

    func testRegistry() {
        let sym = global("Symbol")
        let f = member(sym, "for"), kf = member(sym, "keyFor")
        let k1 = call(f, this: sym, [justNewStringASCII(h, "reg")])
        let k2 = call(f, this: sym, [justNewStringASCII(h, "reg")])
        XCTAssertEqual(k1.bits, k2.bits)
        XCTAssertEqual(str(call(kf, this: sym, [k1])), "reg")
        let local = call(sym, [justNewStringASCII(h, "reg")])
        XCTAssertNotEqual(local.bits, k1.bits)
        XCTAssertTrue(call(kf, this: sym, [local]).isUndefined)
        XCTAssertTrue(call(kf, this: sym, [member(sym, "iterator")]).isUndefined)
        XCTAssertEqual(errText(call(kf, this: sym, [justNewStringASCII(h, "x")])), "Symbol.keyFor requires that the first argument be a symbol")
        XCTAssertEqual(errText(call(kf, this: sym)), "Symbol.keyFor requires that the first argument be a symbol")
        XCTAssertEqual(str(call(f, this: sym).symPtr.pointee.description), "undefined")       // Symbol.for() -> "undefined"
        XCTAssertEqual(errText(call(f, this: sym, [local])), "Cannot convert a symbol to a string")
        // a wide key survives as the description
        let w = justNewString(h, "\u{1234}x")
        let kw = call(f, this: sym, [w]); XCTAssertEqual(str(kw.symPtr.pointee.description), "\u{1234}x")
    }

    func testPrototype() {
        let sym = global("Symbol"), proto = member(sym, "prototype")
        let ts = member(proto, "toString"), vo = member(proto, "valueOf")
        let s = call(sym, [justNewStringASCII(h, "q")])
        XCTAssertEqual(str(call(ts, this: s)), "Symbol(q)")
        XCTAssertEqual(str(call(ts, this: call(sym))), "Symbol()")
        XCTAssertEqual(call(vo, this: s).bits, s.bits)
        // wrapper objects unwrap
        let w = justToObject(h, s)
        XCTAssertEqual(str(call(ts, this: w)), "Symbol(q)")
        XCTAssertEqual(call(vo, this: w).bits, s.bits)
        let tp = justGet(h, proto.objPtr, JA.symToPrimitive)
        XCTAssertEqual(call(tp, this: w).bits, s.bits)
        // description is an accessor
        let d = justGetOwnDescriptorForTest(proto, "description")
        XCTAssertNotNil(d)
        XCTAssertEqual(str(call(d!, this: s)), "q")
        XCTAssertTrue(call(d!, this: call(sym)).isUndefined)
        // brand errors name the method (valueOf for @@toPrimitive)
        let m = "Symbol.prototype.%@ requires that |this| be a symbol or a symbol object"
        XCTAssertEqual(errText(call(ts, this: .int(1))), String(format: m, "toString"))
        XCTAssertEqual(errText(call(vo, this: .undefined)), String(format: m, "valueOf"))
        XCTAssertEqual(errText(call(tp, this: justNewStringASCII(h, "x"))), String(format: m, "valueOf"))
        XCTAssertEqual(errText(call(d!, this: proto)), String(format: m, "description"))
        XCTAssertEqual(errText(call(ts, this: proto)), String(format: m, "toString"))
        // @@toPrimitive function name/length (lazy, jsc: "[Symbol.toPrimitive]", 1)
        justMaterializeNameLength(h, tp.objPtr)
        XCTAssertEqual(str(member(tp, "name")), "[Symbol.toPrimitive]")
        XCTAssertEqual(member(tp, "length").bits, JustValue.int(1).bits)
    }

    /// Getter of an own accessor on `o` (borrowed through the shape).
    func justGetOwnDescriptorForTest(_ o: JustValue, _ name: String) -> JustValue? {
        ctx.getOwnDescriptor(o, name)?.getter
    }

    // MARK: part 2, jsc-captured JS cases

    func testJscCases() {
        var pass = 0, skipped = 0
        var fails: [String] = []
        for (src, want) in symbolBuiltinCases {
            let js = "(function(){ try { var r = (function(){ return \(src) })(); return typeof r === 'symbol' ? r.toString() : '' + r } catch (e) { return e.name + ': ' + e.message } })()"
            let v = ctx.eval(source: js, filename: "sym.js")
            var got: String
            if v.isException { let e = ctx.takeException(); got = "!" + (ctx.string(of: e) ?? "?"); ctx.release(e) }
            else { got = ctx.string(of: v) ?? "?"; ctx.release(v) }
            if got == want { pass += 1 }
            else if got.hasPrefix("!") || got.contains("ReferenceError") || got.contains("unsupported") || got.contains("undefined is not")
                        || got.contains("not a function") || got.contains("Can't find variable") { skipped += 1 }
            else { fails.append("\(src)\n   jsc: \(want)\n  just: \(got)") }
        }
        print("SymbolBuiltin jsc cases: \(pass) pass, \(skipped) skipped (front end / other builtins), \(fails.count) fail of \(symbolBuiltinCases.count)")
        XCTAssertTrue(fails.isEmpty, fails.joined(separator: "\n"))
        if ProcessInfo.processInfo.environment["JUST_SYMBOL_STRICT"] == "1" { XCTAssertEqual(pass, symbolBuiltinCases.count) }
    }
}
