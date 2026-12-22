import XCTest
@testable import Just

/// BLT-21: Number / Boolean / BigInt families. The corpus `Golden/number.jsc.txt` (Tools/blt21/capture.sh, answered
/// by the system jsc) is replayed twice: through the runtime API (always runs: values built in Swift, natives called
/// with justCall/justConstruct) and as JS source (cases the front end cannot compile yet are counted as skipped).
final class NumberBuiltinTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var h: JustHeapPtr { rt.heap }
    override func setUp() { rt = JustRuntime(); ctx = rt.newContext(); justEnterRealm(h, ctx.realm) }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    struct Case { var kind: String; var path: String; var this: Any; var args: [Any]; var want: String }
    static let cases: [Case] = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/number.jsc.txt")
        let text = try! String(contentsOf: url, encoding: .utf8)
        return text.split(separator: "\n").map { line in
            let a = try! JSONSerialization.jsonObject(with: Data(line.utf8), options: [.fragmentsAllowed]) as! [Any]
            return Case(kind: a[0] as! String, path: a[1] as! String, this: a[2], args: a[3] as! [Any], want: a[4] as! String)
        }
    }()

    // MARK: value specs

    func make(_ spec: Any) -> JustValue {
        if let s = spec as? String { XCTAssertEqual(s, "u"); return .undefined }
        if spec is NSNull { return .null }
        if let n = spec as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
        let d = spec as! [String: Any]
        if let n = d["n"] as? String {
            switch n {
            case "NaN": return .double(.nan)
            case "Infinity": return .double(.infinity)
            case "-Infinity": return .double(-.infinity)
            case "-0": return .double(-0.0)
            default: return justNumber(Double(n)!)
            }
        }
        if let s = d["s"] as? String { return justNewString(h, s) }
        if let b = d["b"] as? String { let v = justStringToBigInt(h, justNewString(h, b)); XCTAssertTrue(v.isBigInt); return v }
        if let s = d["sym"] as? String { return justNewSymbol(h, description: justNewString(h, s)) }
        if let w = d["w"] { let p = make(w); let o = justToObject(h, p); justFree(h, p); return o }
        if let kv = d["o"] as? [[Any]] {
            let o = justNewObject(h, proto: justIntrinsicObject(h, .objectProto))
            for e in kv { _ = justDefineValue(h, o, justAtom(h, e[0] as! String), make(e[1]), flags: 7) }
            return .obj(o)
        }
        XCTFail("bad spec \(spec)"); return .undefined
    }

    /// The same value as JS source.
    func js(_ spec: Any) -> String {
        if spec is String { return "undefined" }
        if spec is NSNull { return "null" }
        if let n = spec as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
        let d = spec as! [String: Any]
        if let n = d["n"] as? String { return "(" + n + ")" }
        if let s = d["s"] as? String {
            let q = String(data: try! JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed]), encoding: .utf8)!
            return q
        }
        if let b = d["b"] as? String { return "(" + b + "n)" }
        if let s = d["sym"] as? String { return "Symbol(" + js(["s": s]) + ")" }
        if let w = d["w"] { return "Object(" + js(w) + ")" }
        if let kv = d["o"] as? [[Any]] { return "({" + kv.map { js(["s": $0[0]]) + ":" + js($0[1]) }.joined(separator: ",") + "})" }
        return "?"
    }

    func str(_ v: JustValue) -> String {
        let s = justToString(h, v)
        if s.isException { justFree(h, justTakeException(h)); return "<toString threw>" }
        defer { justFree(h, s) }
        return justStringCellToSwift(s.strPtr)
    }

    func describe(_ r: JustValue) -> String {
        if r.isException {
            let e = justTakeException(h); defer { justFree(h, e) }
            guard e.isObj else { return "!<non-object thrown>" }
            let n = justGet(h, e.objPtr, JA.name), m = justGet(h, e.objPtr, JA.message)
            defer { justFree(h, n); justFree(h, m) }
            return "!" + str(n) + ": " + str(m)
        }
        if r.isObj { return "object:" + str(justBoxedValue(r.objPtr)) }
        return justTypeofName(h, r) + ":" + str(r)
    }

    func resolve(_ path: String) -> JustValue {
        var v = JustValue.obj(justGlobal(h)); justDup(v)
        for p in path.split(separator: ".") {
            let n = justGet(h, v.objPtr, justAtom(h, String(p))); justFree(h, v); v = n
        }
        return v
    }

    func run(_ c: Case) -> String {
        let f = resolve(c.path); defer { justFree(h, f) }
        let this = make(c.this); defer { justFree(h, this) }
        let args = c.args.map { make($0) }; defer { for a in args { justFree(h, a) } }
        let r = args.withUnsafeBufferPointer { b in
            c.kind == "new" ? justConstruct(h, f, newTarget: f, b.baseAddress, b.count) : justCall(h, f, this, b.baseAddress, b.count)
        }
        let out = describe(r)
        if !r.isException { justFree(h, r) }
        return out
    }

    // MARK: tests

    func testCorpusThroughRuntimeAPI() {
        XCTAssertGreaterThan(Self.cases.count, 2000)
        let before = rt.stats.liveObjects
        var fails: [String] = []
        for c in Self.cases {
            let got = run(c)
            if got != c.want { fails.append("\(c.kind) \(c.path) this=\(js(c.this)) args=\(c.args.map(js))\n   jsc: \(c.want)\n  just: \(got)") }
        }
        XCTAssertEqual(rt.stats.liveObjects, before, "wrapper / option objects leaked")
        print("NumberBuiltin runtime-API corpus: \(Self.cases.count - fails.count) pass, \(fails.count) fail of \(Self.cases.count)")
        XCTAssertTrue(fails.isEmpty, fails.prefix(60).joined(separator: "\n"))
    }

    func testCorpusAsJS() {
        var pass = 0, skipped = 0
        var fails: [String] = []
        for c in Self.cases {
            let args = c.args.map(js).joined(separator: ",")
            let callArgs = ([js(c.this)] + c.args.map(js)).joined(separator: ",")
            let expr = c.kind == "new" ? "new \(c.path)(\(args))" : "\(c.path).call(\(callArgs))"
            let src = "(function(){ try { var r = \(expr); return (typeof r === 'object' && r !== null) ? 'object:' + String(r.valueOf()) : typeof r + ':' + String(r) } catch (e) { return '!' + e.name + ': ' + e.message } })()"
            let v = ctx.eval(source: src, filename: "num.js")
            var got: String
            if v.isException { let e = ctx.takeException(); got = "?" + (ctx.string(of: e) ?? "?"); ctx.release(e) }
            else { got = ctx.string(of: v) ?? "?"; ctx.release(v) }
            if got == c.want { pass += 1 }
            else if got.hasPrefix("?") || got.contains("unsupported") || got.contains("Can't find variable") {
                if skipped == 0 { print("NumberBuiltin JS corpus: first skip: \(got.prefix(160))") }
                skipped += 1
            }
            else { fails.append("\(expr)\n   jsc: \(c.want)\n  just: \(got)") }
        }
        print("NumberBuiltin JS corpus: \(pass) pass, \(skipped) skipped (front end), \(fails.count) fail of \(Self.cases.count)")
        XCTAssertTrue(fails.isEmpty, fails.prefix(40).joined(separator: "\n"))
    }

    func testStructureAndLinks() {
        let g = justGlobal(h)
        let num = justGet(h, g, JA.Number); defer { justFree(h, num) }
        XCTAssertEqual(num.bits, justIntrinsic(h, .numberCtor).bits)
        for a in [JA.parseInt, JA.parseFloat] {
            let x = justGet(h, num.objPtr, a), y = justGet(h, g, a)
            XCTAssertTrue(x.isObj); XCTAssertEqual(x.bits, y.bits, "Number.\(justAtomToSwiftString(h, a)) === global")
            justFree(h, x); justFree(h, y)
        }
        // Number.prototype is a Number object with value +0; Boolean.prototype a Boolean false; BigInt.prototype ordinary
        let np = justIntrinsicObject(h, .numberProto)!
        XCTAssertEqual(np.pointee.classID, JustClass.number.rawValue); XCTAssertEqual(justBoxedValue(np).bits, JustValue.int(0).bits)
        let bp = justIntrinsicObject(h, .booleanProto)!
        XCTAssertEqual(bp.pointee.classID, JustClass.boolean.rawValue)
        XCTAssertEqual(justIntrinsicObject(h, .bigintProto)!.pointee.classID, JustClass.object.rawValue)
        // ToObject wrappers find the prototypes
        let w = justToObject(h, justNewBigInt(h, 5)); defer { justFree(h, w) }
        XCTAssertEqual(w.objPtr.pointee.shape.pointee.proto, justIntrinsicObject(h, .bigintProto))
        // global value properties: own, non-writable/enumerable/configurable, first in JSC order
        let gs = g.pointee.shape
        for (i, a) in [JA.NaN, JA.undefined, JA.Infinity].enumerated() {
            let k = justShapeFind(gs, a)
            XCTAssertEqual(k, Int32(i)); XCTAssertEqual(justShapePropFlags(gs, k) & 7, 0)
        }
    }

    func testNewBigIntAndNewTarget() {
        let big = resolve("BigInt"); defer { justFree(h, big) }
        let r = justConstruct(h, big, newTarget: big, nil, 0)
        XCTAssertEqual(describe(r), "!TypeError: function is not a constructor")
        XCTAssertTrue(justIsConstructor(h, big))
        // new Number(1) with a new.target whose prototype is a plain object
        let num = resolve("Number"); defer { justFree(h, num) }
        let one = JustValue.int(1)
        let w = withUnsafePointer(to: one) { justConstruct(h, num, newTarget: num, $0, 1) }
        XCTAssertEqual(w.objPtr.pointee.shape.pointee.proto, justIntrinsicObject(h, .numberProto))
        justFree(h, w)
    }

    func testToLocaleStringNullArguments() {
        let f = resolve("Number.prototype.toLocaleString"); defer { justFree(h, f) }
        var a = JustValue.null
        let r1 = withUnsafePointer(to: &a) { justCall(h, f, .int(1), $0, 1) }
        XCTAssertEqual(describe(r1), "!TypeError: null is not an object")
        let two: [JustValue] = [.undefined, .null]
        let r2 = two.withUnsafeBufferPointer { justCall(h, f, .int(1), $0.baseAddress, 2) }
        XCTAssertEqual(describe(r2), "!TypeError: null is not an object")
    }
}
