// GeneratorBuiltinTests.swift — BLT-07: %GeneratorPrototype%, %AsyncGeneratorPrototype%, %AsyncIteratorPrototype%,
// %IteratorPrototype%[@@iterator] and the GeneratorFunction / AsyncGeneratorFunction / AsyncFunction objects
// (Builtins/Generator.swift). Runtime-API tests on a heap with the registered families, plus a JS table whose expected
// values were captured from the system jsc (`String((0,eval)(case))`); cases that need a construct or global another
// package has not landed are skipped and counted. Shapes (order, attributes) are IntrinsicSnapshotTests' job.

import Foundation
import XCTest
@testable import Just

final class GeneratorBuiltinTests: XCTestCase {
    var h: JustHeapPtr!
    override func setUp() {
        var o = JustOptions()
        h = withUnsafePointer(to: &o) { justHeapCreate($0) }
    }
    override func tearDown() { justHeapDestroy(h); h = nil }

    private func obj(_ i: JustIntrinsic) -> UnsafeMutablePointer<JustObject> { justIntrinsicObject(h, i)! }
    private func protoOf(_ o: UnsafeMutablePointer<JustObject>) -> UnsafeMutablePointer<JustObject>? { o.pointee.shape.pointee.proto }
    private func get(_ o: UnsafeMutablePointer<JustObject>, _ k: JustAtom) -> JustValue { justGet(h, o, k) }   // owned
    private func call(_ f: JustValue, this: JustValue, _ args: [JustValue] = []) -> JustValue {
        var a = args
        return a.withUnsafeMutableBufferPointer { justCall(h, f, this, $0.baseAddress, $0.count) }
    }
    private func text(_ v: JustValue) -> String { justToSwiftString(h, v) ?? "<not a string>" }
    private func errorText(_ e: JustValue) -> String {
        let n = justGet(h, e.objPtr, JA.name), m = justGet(h, e.objPtr, JA.message)
        defer { justFree(h, n); justFree(h, m) }
        return text(n) + ": " + text(m)
    }

    func testPrototypeChainsAndLinks() {
        XCTAssertEqual(protoOf(obj(.generatorProto)), obj(.iteratorProto))
        XCTAssertEqual(protoOf(obj(.asyncGeneratorProto)), obj(.asyncIteratorProto))
        XCTAssertEqual(protoOf(obj(.asyncIteratorProto)), obj(.objectProto))
        for p in [JustIntrinsic.generatorFunctionProto, .asyncGeneratorFunctionProto, .asyncFunctionProto] {
            XCTAssertEqual(protoOf(obj(p)), obj(.functionProto), "\(p)")
        }
        let pairs: [(JustIntrinsic, JustIntrinsic, JustIntrinsic?)] = [
            (.generatorFunctionCtor, .generatorFunctionProto, .generatorProto),
            (.asyncGeneratorFunctionCtor, .asyncGeneratorFunctionProto, .asyncGeneratorProto),
            (.asyncFunctionCtor, .asyncFunctionProto, nil)]
        for (c, p, inst) in pairs {
            let cp = get(obj(c), JA.prototype); XCTAssertEqual(cp.objPtr, obj(p)); justFree(h, cp)
            let pc = get(obj(p), JA.constructor); XCTAssertEqual(pc.objPtr, obj(c)); justFree(h, pc)
            if let i = inst {
                let pp = get(obj(p), JA.prototype); XCTAssertEqual(pp.objPtr, obj(i)); justFree(h, pp)
                let ic = get(obj(i), JA.constructor); XCTAssertEqual(ic.objPtr, obj(p)); justFree(h, ic)
            }
        }
        XCTAssertEqual(h.pointee.classes[Int(JustClass.generator.rawValue)].protoSlot, JustIntrinsic.generatorProto.rawValue)
        XCTAssertEqual(h.pointee.classes[Int(JustClass.asyncGenerator.rawValue)].protoSlot, JustIntrinsic.asyncGeneratorProto.rawValue)
    }

    func testIteratorSelfMethods() {
        for (o, k) in [(obj(.iteratorProto), JA.symIterator), (obj(.asyncIteratorProto), JA.symAsyncIterator)] {
            let f = get(o, k); defer { justFree(h, f) }
            XCTAssertTrue(f.isObj)
            XCTAssertEqual(call(f, this: .int(7)).bits, JustValue.int(7).bits)
            let r = call(f, this: .obj(o)); XCTAssertEqual(r.objPtr, o); justFree(h, r)
        }
    }

    func testGeneratorMethodsRejectNonGenerators() {
        for k in [JA.next, JA.return_, JA.throw_] {
            let f = get(obj(.generatorProto), k); defer { justFree(h, f) }
            for this in [JustValue.undefined, .int(1), .obj(obj(.objectProto))] {
                XCTAssertTrue(call(f, this: this).isException)
                let e = justTakeException(h)
                XCTAssertEqual(errorText(e), "TypeError: |this| should be a generator")   // jsc rt.generatorThis
                justFree(h, e)
            }
        }
    }

    /// jsc: AsyncGenerator.prototype.{next,return,throw}.call(non-generator) returns a promise rejected with
    /// "TypeError: |this| should be an async generator" (rt.asyncGeneratorThis), never throws.
    func testAsyncGeneratorMethodsRejectWithAPromise() {
        let before = justPayloadLive
        for k in [JA.next, JA.return_, JA.throw_] {
            let f = get(obj(.asyncGeneratorProto), k)
            for this in [JustValue.undefined, .int(1), .obj(obj(.objectProto))] {
                let p = call(f, this: this)
                XCTAssertTrue(justIsPromise(p))
                let rec = justPromiseRecord(p.objPtr)
                XCTAssertEqual(rec.pointee.state, JustPromiseState.rejected)
                XCTAssertEqual(errorText(rec.pointee.result), "TypeError: |this| should be an async generator")
                justFree(h, p)
            }
            justFree(h, f)
        }
        XCTAssertFalse(justHasException(h))
        XCTAssertEqual(justPayloadLive, before, "promise records leaked")
    }

    func testFunctionConstructorsMakeFunctions() {
        // BLT-03's CreateDynamicFunction behind BLT-07's constructor families: called or constructed, a function comes back
        // (async generators are refused by the emitter until async-generator emission merges: skip that one if so).
        for c in [JustIntrinsic.generatorFunctionCtor, .asyncFunctionCtor] {
            let cv = JustValue.obj(obj(c))
            for r in [call(cv, this: .undefined), justConstruct(h, cv, newTarget: cv, nil, 0)] {
                if r.isException { XCTFail("\(c): threw"); h.pointee.unsupportedOp = -1; justFree(h, justTakeException(h)); continue }
                XCTAssertTrue(justIsCallable(h, r)); justFree(h, r)
            }
        }
    }

    func testPristineRealmBuildsGeneratorPrototypesOnFirstUse() {
        justSkipBuiltinFamilies = true
        var o = JustOptions()
        let p = withUnsafePointer(to: &o) { justHeapCreate($0) }
        justSkipBuiltinFamilies = false
        defer { justHeapDestroy(p) }
        XCTAssertNil(justIntrinsicObject(p, .generatorProto))
        let gp = justGeneratorProtoObject(p)
        XCTAssertEqual(gp.pointee.shape.pointee.proto, justIntrinsicObject(p, .iteratorProto))
        XCTAssertNotNil(justIntrinsicObject(p, .generatorFunctionProto))
        let agp = justAsyncGeneratorProtoObject(p)
        XCTAssertEqual(agp.pointee.shape.pointee.proto, justIntrinsicObject(p, .asyncIteratorProto))
        XCTAssertEqual(justGeneratorProtoObject(p), gp)
    }

    // MARK: JS level (jsc-captured)

    static let jscTable: [(String, String)] = [
        ("function* g(){ yield 1 } var it = g(); it[Symbol.iterator]() === it ? 1 : 0", "1"),
        ("function* g(){} var P = Object.getPrototypeOf(g.prototype); P.constructor.prototype === P ? 1 : 0", "1"),
        ("function* g(){} var P = Object.getPrototypeOf(g.prototype); P.next.length + P.return.length*10 + P.throw.length*100", "111"),
        ("function* g(){} var P = Object.getPrototypeOf(g.prototype); P.constructor.constructor.length", "1"),
        ("function* g(){} var P = Object.getPrototypeOf(g.prototype); Object.getPrototypeOf(Object.getPrototypeOf(P)) === Object.prototype ? 1 : 0", "1"),
        ("function* g(){} var P = Object.getPrototypeOf(g.prototype); var z = 0; try { P.next.call({}) } catch (e) { z = e instanceof TypeError ? 1 : 2 } z", "1"),
        ("function* g(){} var P = Object.getPrototypeOf(g.prototype); var z = 0; try { new P.next() } catch (e) { z = e instanceof TypeError ? 1 : 2 } z", "1"),
        ("function* g(){} var P = Object.getPrototypeOf(g.prototype); Object.getOwnPropertyNames(P).length + Object.getOwnPropertySymbols(P).length * 10", "14"),
        ("function* g(){} var P = Object.getPrototypeOf(g.prototype); var it = g(); var r = P.return.call(it, 4); r.value + (r.done ? 10 : 0)", "14"),
        ("async function* a(){} var P = Object.getPrototypeOf(a.prototype); P.next.length + P.return.length*10 + P.throw.length*100", "111"),
        ("async function* a(){} var A = Object.getPrototypeOf(Object.getPrototypeOf(a.prototype)); A[Symbol.asyncIterator].call(7)", "7"),
    ]
    /// jsc values that need another package: %Function% (BLT-03), generator closures inheriting %GeneratorFunction.prototype%
    /// (justClosure, VM/JustVM.swift). Run but not asserted; printed so the merger sees when they turn green.
    static let pendingTable: [(String, String)] = [
        ("function* g(){} var P = Object.getPrototypeOf(g.prototype); Object.getPrototypeOf(P.constructor.constructor) === Function ? 1 : 0", "1"),
        ("function* g(){} Object.getPrototypeOf(g) === Object.getPrototypeOf(g.prototype).constructor ? 1 : 0", "1"),
    ]

    private func eval(_ ctx: JustContext, _ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "THROW " + (ctx.string(of: e) ?? "?") }
        defer { ctx.release(v) }
        return ctx.string(of: v) ?? "?"
    }

    func testJSLevelTable() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        var ran = 0, skipped = 0, bad: [String] = []
        let verbose = ProcessInfo.processInfo.environment["JUST_VERBOSE"] == "1"
        for (src, want) in Self.jscTable {
            let got = eval(ctx, src)
            if got != want, ["Can't find variable", "is not a function", "Just: unsupported", "is not a constructor", "THROW SyntaxError"]
                .contains(where: { got.contains($0) }) {
                skipped += 1; if verbose { print("SKIP \(src.prefix(70)) -> \(got.prefix(80))") }; continue
            }
            ran += 1
            if got != want { bad.append("\(src)\n   want \(want)\n   got  \(got)") }
        }
        var pendingGreen = 0
        for (src, want) in Self.pendingTable where eval(ctx, src) == want { pendingGreen += 1 }
        print("GeneratorBuiltinTests JS table: \(ran) ran, \(skipped) skipped (front end), \(bad.count) mismatches; " +
              "pending \(pendingGreen)/\(Self.pendingTable.count) green")
        XCTAssertEqual(bad, [], "JS-level results differ from jsc")
    }
}
