// CollectionsTests.swift — BLT-16: Map / Set / iterators / Set methods / Map.groupBy / getOrInsert*.
//
// Table: Golden/collections.cases.txt run under the system jsc by Tools/blt16/capture.sh (-> collections.jsc.txt:
// "<log>|<completion or THROW Name: message>" per case). The same cases run here with the same helpers
// (Golden/collections.helpers.js; `log`, `arr`, `iterable` are host natives here, plain JS in the capture).
// The compiler subset has no strings/classes yet, so every case is numbers + objects + functions; subclassing
// and string keys are covered at the runtime-API level below. jsc's "(evaluating '...')" source tails are
// compared exactly (PARSE-24); `callWith` is defined in JS as in the capture, since jsc quotes its call text.

import Foundation
import XCTest
@testable import Just

final class CollectionsTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var logged: [String] = []
    var h: JustHeapPtr { ctx.h }

    override func setUp() {
        rt = JustRuntime(); ctx = rt.newContext()
        ctx.registerNativeFunction("log", length: 1) { [unowned self] c, _, a in
            self.logged.append(c.string(of: a.count > 0 ? a[0] : c.undefined) ?? "?"); return c.undefined
        }
        ctx.registerNativeFunction("arr", length: 0) { c, _, a in c.makeArray(a.map { c.retain($0) }) }
        ctx.registerNativeFunction("len", length: 1) { c, _, a in c.number(c.arrayLength(a[0]) ?? -1) }
        ctx.registerNativeFunction("at", length: 2) { c, _, a in c.get(a[0], index: UInt32(c.toInt32(a[1]) ?? 0)) }
        ctx.registerNativeFunction("contains", length: 2) { c, _, a in
            let n = c.arrayLength(a[0]) ?? 0
            for i in 0..<n { let e = c.get(a[0], index: UInt32(i)); defer { c.release(e) }; if justStrictEquals(e, a[1]) { return c.bool(true) } }
            return c.bool(false)
        }
        // As the capture defines it (Tools/blt16/capture_collections.js): JSC's source appender quotes its call text.
        let cw = ctx.eval(source: "function callWith(f, t) { return f.apply(t, Array.prototype.slice.call(arguments, 2)); }", filename: "h.js")
        ctx.release(cw)
        ctx.registerNativeFunction("iterable", length: 1) { c, _, a in
            let o = c.makeObject()
            _ = justDefineValue(c.h, o.objPtr, JA.symIterator, c.retain(a.count > 0 ? a[0] : c.undefined), flags: JP.cwe)
            return o
        }
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden")
    static func read(_ n: String) -> String { try! String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8) }

    @discardableResult
    func run(_ src: String) -> String {
        logged = []
        let v = ctx.eval(source: src, filename: "t.js")
        defer { ctx.release(v) }
        let tail: String
        if v.isException {
            let e = ctx.takeException(); defer { ctx.release(e) }
            var s = ctx.string(of: e) ?? "?"
            if justIsError(e) { s = "THROW " + s } else { s = "THROW " + s }
            tail = s
        } else { tail = ctx.string(of: v) ?? "?" }
        return logged.joined(separator: ",") + "|" + tail
    }

    func testJscTable() { compare("collections.cases.txt", "collections.jsc.txt") }

    /// Cases that need Symbol / Object / Iterator (other builtin packages): skipped until those globals exist.
    func testJscTableNeedingOtherBuiltins() throws {
        if run("Symbol").contains("THROW") || run("Object").contains("THROW") || run("Iterator").contains("THROW") {
            throw XCTSkip("Symbol/Object/Iterator are not installed yet")
        }
        compare("collections.later.txt", "collections.later.jsc.txt")
    }

    func compare(_ casesFile: String, _ goldFile: String) {
        XCTAssertEqual(run(Self.read("collections.helpers.js")), "|undefined")
        let cases = Self.read(casesFile).split(separator: "\n").map(String.init)
        let gold = Self.read(goldFile).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertGreaterThanOrEqual(gold.count, cases.count)
        var bad: [String] = []
        for (i, src) in cases.enumerated() {
            let want = gold[i]
            let got = run(src)
            if got != want { bad.append("[\(i + 1)] \(src)\n    jsc : \(want)\n    just: \(got)") }
        }
        XCTAssertEqual(bad.count, 0, "\(bad.count) of \(cases.count) cases differ from jsc:\n" + bad.joined(separator: "\n"))
    }

    // MARK: runtime API (what the compiler subset cannot express yet)

    func global(_ n: String) -> JustValue { ctx.get(ctx.global, n) }

    func testConstructorHonoursNewTargetAndStringKeys() {
        let mapC = global("Map")
        let nt = ctx.eval(source: "function F(){}; F.prototype.tag = 7; F", filename: "t.js")
        let m = ctx.construct(mapC, args: [], newTarget: nt)
        XCTAssertFalse(m.isException)
        let p = ctx.getPrototype(m)
        let np = ctx.get(nt, "prototype")
        XCTAssertEqual(p.bits, np.bits)                                           // newTarget.prototype
        XCTAssertEqual(ctx.toDouble(ctx.get(p, "tag")), 7)
        XCTAssertNotEqual(p.bits, ctx.get(mapC, "prototype").bits)
        ctx.release(np)
        // methods still work on a subclass-like instance (brand = the payload, not the prototype)
        let k = ctx.string("key"), k2 = ctx.string("ke" + "y")
        let setFn = ctx.get(ctx.get(mapC, "prototype"), "set"), getFn = ctx.get(ctx.get(mapC, "prototype"), "get")
        let r = ctx.call(setFn, this: m, args: [k, ctx.number(5)])
        XCTAssertTrue(r.isObj)
        let v = ctx.call(getFn, this: m, args: [k2])
        XCTAssertEqual(ctx.toDouble(v), 5)
        [r, v, m, nt, k, k2, setFn, getFn].forEach { ctx.release($0) }
    }

    func testIterableFromArrayUsesFastPathAndTolerance() {
        let arr = ctx.makeArray([ctx.makeArray([ctx.number(1), ctx.number(2)]), ctx.makeArray([ctx.number(3), ctx.number(4)])])
        let m = ctx.construct(global("Map"), args: [arr])
        XCTAssertFalse(m.isException)
        let t = justMapTable(m.objPtr)
        XCTAssertEqual(t.pointee.live, 2)
        let s = ctx.construct(global("Set"), args: [ctx.string("abca")])
        XCTAssertEqual(justMapTable(s.objPtr).pointee.live, 3)
        // every Map entry is a [k, v] object; a primitive entry throws
        let bad = ctx.construct(global("Map"), args: [ctx.makeArray([ctx.number(1)])])
        XCTAssertTrue(bad.isException)
        let e = ctx.takeException(); XCTAssertEqual(ctx.string(of: e), "TypeError: Type error")
        [arr, m, s, e].forEach { ctx.release($0) }
    }

    func testNoLeaksOrPinnedTables() {
        rt.collectGarbage()
        let live0 = h.pointee.liveObjects, pay0 = justPayloadLive
        let v = ctx.eval(source: """
            (function(){ var n = 0;
              for (var i = 0; i < 300; i++) { var m = new Map(); m.set(i, {a: m}); var s = new Set(); s.add(m); s.add(s);
                var it = m.entries(); it.next(); var it2 = s.values();
                s.union(m); s.intersection(s); s.symmetricDifference(new Set()); n++ }
              return n })()
            """, filename: "t.js")
        XCTAssertEqual(ctx.toDouble(v), 300)
        ctx.release(v)
        rt.collectGarbage()
        XCTAssertEqual(h.pointee.liveObjects, live0)
        XCTAssertEqual(justPayloadLive, pay0)
    }

    func testIteratorPinsReleasedOnCompletion() {
        let v = ctx.eval(source: "var mm = new Map(); mm.set(1, 1); var ii = mm.keys(); ii.next(); ii.next(); mm", filename: "t.js")
        XCTAssertEqual(justMapTable(v.objPtr).pointee.iterating, 0)                     // exhausted iterator unpins
        ctx.release(v)
    }

    /// A user `add` / `set` found through newTarget.prototype: called per element, the iterator is closed when it throws.
    func testUserAdderIsCalledAndIteratorClosedOnThrow() {
        XCTAssertEqual(run(Self.read("collections.helpers.js")), "|undefined")
        _ = run("function F(){}; F.prototype.add = function(v){ log(v); if (v == 2) throw 9 }; F.prototype.set = function(k, v){ log(k * 100 + v); if (k == 2) throw 8 }")
        let nt = ctx.eval(source: "F", filename: "t.js")
        logged = []
        let it3 = ctx.eval(source: "it(3)", filename: "t.js")
        let r = ctx.construct(global("Set"), args: [it3], newTarget: nt)
        XCTAssertTrue(r.isException)
        let e = ctx.takeException(); XCTAssertEqual(ctx.string(of: e), "9")
        XCTAssertEqual(logged.joined(separator: ","), "1,2,-1")
        logged = []
        let pr3 = ctx.eval(source: "pr(3)", filename: "t.js")
        let r2 = ctx.construct(global("Map"), args: [pr3], newTarget: nt)
        XCTAssertTrue(r2.isException)
        let e2 = ctx.takeException(); XCTAssertEqual(ctx.string(of: e2), "8")
        XCTAssertEqual(logged.joined(separator: ","), "110,220,-1")
        [nt, it3, e, pr3, e2].forEach { ctx.release($0) }
    }

    /// GetSetRecord reads `size`, then `has`, then `keys` (observable through accessors), then calls keys().
    func testSetRecordReadOrder() {
        var order: [String] = []
        let hasFn = ctx.eval(source: "(function(){ return false })", filename: "t.js")
        let keysFn = ctx.eval(source: "(function(){ log(4); return { next: function(){ return { done: true } } } })", filename: "t.js")
        let o = ctx.makeObject()
        for (name, val) in [("size", ctx.number(0)), ("has", hasFn), ("keys", keysFn)] {
            let g = ctx.eval(source: "(function(){ log(\(["size": 1, "has": 2, "keys": 3][name]!)); return undefined })", filename: "t.js")
            // the getter returns the prepared value through a host native
            ctx.registerNativeFunction("get_" + name, length: 0) { c, _, _ in
                order.append(name); return c.retain(val)
            }
            ctx.release(g)
            XCTAssertTrue(ctx.defineAccessor(o, name, getter: global("get_" + name), setter: ctx.undefined, attributes: [.configurable]))
        }
        let setOne = ctx.eval(source: "new Set()", filename: "t.js")
        let un = ctx.get(setOne, "union")
        logged = []
        let r = ctx.call(un, this: setOne, args: [o])
        XCTAssertFalse(r.isException)
        XCTAssertEqual(order, ["size", "has", "keys"])
        XCTAssertEqual(logged, ["4"])
        [r, un, setOne, o].forEach { ctx.release($0) }
    }

    // MARK: - PERF-MAPSET

    /// PERF-MAPSET: in-place hashing / comparison of string and Int32 keys (cells of every kind, -0, NaN, int and
    /// double spellings of one number), the direct for-of step over Map / Set iterators and every way out of it
    /// (patched or own `next`, `return`, @@iterator, the wrong iterator class, mutation while iterating), forEach
    /// through the reused callback frame. Expected text captured from jsc.
    func testFastPathsMatchJsc() {
        let v = ctx.eval(source: Self.read("mapsetfast.js"), filename: "mapsetfast.js")
        if v.isException {
            let e = ctx.takeException(); defer { ctx.release(e) }
            return XCTFail("THROW " + (ctx.string(of: e) ?? "?"))
        }
        defer { ctx.release(v) }
        let got = (ctx.string(of: v) ?? "?").split(separator: "\n", omittingEmptySubsequences: false)
        let want = Self.read("mapsetfast.jsc.txt").split(separator: "\n", omittingEmptySubsequences: true)
        XCTAssertEqual(got.count, want.count)
        XCTAssertGreaterThan(want.count, 60)
        for (g, w) in zip(got, want) { XCTAssertEqual(String(g), String(w)) }
    }

    func testFastPathsLeakNothing() {
        let src = """
        (() => {
            let n = 0;
            const fresh = s => s.split('').join('');
            const m = new Map(), s = new Set();
            for (let i = 0; i < 200; i++) { const k = fresh('key' + (i % 40)); m.set(k, {i}); m.set(i % 7, [k]); s.add(k); s.add(i % 5); s.add({}); }
            for (const [k, v] of m) n += typeof k === 'string' ? k.length : v.length;
            for (const e of s.entries()) n += e.length;
            for (const k of m.keys()) { if (k === 'key3') break; }
            try { for (const e of m) { if (e[0] === 'key5') throw {at: 5}; } } catch (e) { n += e.at; }
            m.forEach(function (v, k) { if (k === 3) m.delete(4); n++; });
            try { s.forEach(function (v) { if (v === 2) throw {at: 2}; }); } catch (e) { n += e.at; }
            const it = m.entries(); it.next(); const [a, b] = it; n += a.length + b.length;
            for (let i = 0; i < 40; i += 2) m.delete(fresh('key' + i));
            m.set(fresh('key1'), null); s.clear();
            return n + m.size + s.size;
        })()
        """
        func once() -> String {
            let v = ctx.eval(source: src, filename: "leak.js")
            if v.isException { ctx.release(ctx.takeException()); return "THROW" }
            defer { ctx.release(v) }
            return ctx.string(of: v) ?? "?"
        }
        let first = once()
        XCTAssertNotEqual(first, "THROW")
        let before = rt.stats.liveObjects, payloads = justPayloadLive
        XCTAssertEqual(once(), first)
        XCTAssertEqual(rt.stats.liveObjects, before)
        XCTAssertEqual(justPayloadLive, payloads)
    }

    /// The table API under the natives: justMapPut borrows its key (a strong table takes its own reference only on
    /// insert), justMapSet still consumes it; both find a key by content, and the probe agrees with justMapHash.
    func testMapPutBorrowsItsKey() {
        let m = justNewMapObject(h, proto: nil, class: .map)
        let t = justMapTable(m.objPtr)
        let k1 = ctx.string("shared-key"), k2 = ctx.string("shared-key")
        XCTAssertNotEqual(k1.bits, k2.bits)
        let rc1 = k1.cellRC.pointee, rc2 = k2.cellRC.pointee
        XCTAssertEqual(justMapPut(h, t, key: k1, value: .int(1)), 0)
        XCTAssertEqual(k1.cellRC.pointee, rc1 + 1)                    // inserted: the table's own reference
        XCTAssertEqual(justMapPut(h, t, key: k2, value: .int(2)), 0)
        XCTAssertEqual(k2.cellRC.pointee, rc2)                        // present: untouched
        justDup(k2)
        XCTAssertEqual(justMapSet(h, t, key: k2, value: .int(3)), 0)  // consumes the extra reference
        XCTAssertEqual(k2.cellRC.pointee, rc2)
        XCTAssertEqual(justMapFind(h, t, k2), 0)
        XCTAssertEqual(t.pointee.entries![0].value.bits, JustValue.int(3).bits)
        XCTAssertEqual(t.pointee.entries![0].hash, justMapHash(h, k1))
        for (i, key) in [JustValue.int(7), .double(7.5), .int(0), .double(.nan), .trueValue, .null].enumerated() {
            XCTAssertEqual(justMapPut(h, t, key: key, value: .int(Int32(i))), Int32(i + 1))
            XCTAssertEqual(t.pointee.entries![i + 1].hash, justMapHash(h, key))
        }
        XCTAssertEqual(justMapFind(h, t, .double(7)), 1)
        XCTAssertEqual(justMapFind(h, t, .double(-0.0)), 3)
        XCTAssertEqual(justMapPut(h, t, key: .double(-0.0), value: .int(9)), 3)
        XCTAssertEqual(justMapFind(h, t, .double(-.nan)), 4)
        XCTAssertEqual(justMapFind(h, t, .int(8)), -1)
        XCTAssertEqual(t.pointee.live, 7)
        ctx.release(m); ctx.release(k1); ctx.release(k2)
    }
}
