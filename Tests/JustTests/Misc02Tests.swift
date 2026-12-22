// Misc02Tests.swift — MISC-02: Uint8Array base64 / hex (Builtins/TypedBase64.swift), Array.fromAsync
// (Builtins/ArrayFromAsync.swift) and the CORE-19 iteration protectors' guarded-write barrier (VM/Iteration.swift,
// Runtime/Shape.swift `justShapeGuard`, Props `justGuardCheck`, IC `justPutFieldMiss`).
//
// Goldens from the system jsc (Tools/misc02/capture.sh):
// * Golden/base64.js -> base64.jsc.txt: edge cases (option read order, texts, whitespace, alphabets, detach) and a
//   slice of a 216k-case black-box sweep of fromBase64 / setFromBase64 / fromHex / setFromHex.
// * Golden/fromasync.cases.txt, protector.cases.txt -> *.jsc.txt: one fresh realm per case after misc02.prelude.js;
//   the output is the case's `log` after the microtask queue is drained (ticks t1..tn = the microtask clock).
// * Error texts: the `rt.b64.*` / `rt.fromAsync.*` probes against the Swift texts and the engine's own throw.

import Foundation
import XCTest
@testable import Just

final class Misc02Tests: XCTestCase {
    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden")
    static func read(_ n: String) -> String { try! String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8) }
    static func lines(_ n: String) -> [String] {
        var l = read(n).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if l.last == "" { l.removeLast() }
        return l
    }

    /// A fresh runtime with the jsc shell's `print` (into `out`) and `drainMicrotasks`.
    static func withContext<T>(options: JustOptions = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment),
                               _ body: (JustRuntime, JustContext, () -> [String]) -> T) -> T {
        let rt = JustRuntime(options: options)
        defer { rt.teardown() }
        let ctx = rt.newContext()
        let box = Misc02PrintBox()
        ctx.defineFunction(on: ctx.global, name: "print", length: 1) { c, _, args in
            box.out.append(args.map { c.string(of: $0) ?? "?" }.joined(separator: " "))
            return .undefined
        }
        ctx.defineFunction(on: ctx.global, name: "drainMicrotasks", length: 0) { c, _, _ in _ = c.drainMicrotasks(); return .undefined }
        return body(rt, ctx, { box.out })
    }
    static func eval(_ ctx: JustContext, _ src: String) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "THROW " + (ctx.string(of: e) ?? "?") }
        defer { ctx.release(v) }
        return ctx.string(of: v) ?? "?"
    }
    /// One case of a `log` table, as capture.sh runs it under jsc.
    static func runCase(_ src: String, options: JustOptions = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)) -> String {
        withContext(options: options) { _, ctx, _ in
            let pre = eval(ctx, read("misc02.prelude.js"))
            if pre.hasPrefix("THROW") { return pre }
            let r = eval(ctx, "var log = []; try { \(src)\n} catch (e) { log.push('sync:' + e.name + ':' + e.message) }")
            if r.hasPrefix("THROW") { return r }
            _ = ctx.drainMicrotasks()
            return eval(ctx, "JSON.stringify(log)")
        }
    }
    func table(_ name: String) {
        let cases = Self.lines("\(name).cases.txt"), gold = Self.lines("\(name).jsc.txt")
        XCTAssertEqual(cases.count, gold.count)
        var bad: [String] = []
        let trace = ProcessInfo.processInfo.environment["JUST_TRACE"] == "1"
        for (i, src) in cases.enumerated() {
            if trace { FileHandle.standardError.write("CASE [\(i + 1)]\n".data(using: .utf8)!) }
            let got = Self.runCase(src)
            if got != gold[i] { bad.append("[\(i + 1)] \(src)\n    jsc : \(gold[i])\n    just: \(got)") }
        }
        print("Misc02Tests.\(name): \(cases.count - bad.count)/\(cases.count) cases match jsc")
        XCTAssertTrue(bad.isEmpty, "\(bad.count) mismatches:\n" + bad.joined(separator: "\n"))
    }

    // MARK: base64 / hex

    func testBase64Corpus() {
        let gold = Self.lines("base64.jsc.txt")
        let got: [String] = Self.withContext { _, ctx, out in
            let r = Self.eval(ctx, Self.read("base64.js"))
            if r.hasPrefix("THROW") { return [r] }
            return out()
        }
        XCTAssertEqual(got.count, gold.count)
        var bad = 0
        for i in 0..<min(got.count, gold.count) where got[i] != gold[i] {
            bad += 1
            if bad <= 20 { XCTFail("line \(i + 1)\n    jsc : \(gold[i])\n    just: \(got[i])") }
        }
        print("Misc02Tests.base64: \(gold.count - bad)/\(gold.count) lines match jsc")
    }

    func testBase64Texts() {
        let rows: [(String, StaticString)] = [
            ("rt.b64.fromB64String", JustB64Text.fromB64String), ("rt.b64.fromB64Options", JustB64Text.fromB64Options),
            ("rt.b64.fromB64Alphabet", JustB64Text.fromB64Alphabet), ("rt.b64.fromB64LastChunk", JustB64Text.fromB64LastChunk),
            ("rt.b64.fromB64Invalid", JustB64Text.fromB64Invalid), ("rt.b64.fromHexString", JustB64Text.fromHexString),
            ("rt.b64.fromHexOdd", JustB64Text.fromHexOdd), ("rt.b64.fromHexChars", JustB64Text.fromHexChars),
            ("rt.b64.toB64This", JustB64Text.toB64This), ("rt.b64.toB64Options", JustB64Text.toB64Options),
            ("rt.b64.toB64Alphabet", JustB64Text.toB64Alphabet), ("rt.b64.toHexThis", JustB64Text.toHexThis),
            ("rt.b64.setB64This", JustB64Text.setB64This), ("rt.b64.setB64String", JustB64Text.setB64String),
            ("rt.b64.setB64Options", JustB64Text.setB64Options), ("rt.b64.setB64Alphabet", JustB64Text.setB64Alphabet),
            ("rt.b64.setB64LastChunk", JustB64Text.setB64LastChunk), ("rt.b64.setB64Invalid", JustB64Text.setB64Invalid),
            ("rt.b64.setHexThis", JustB64Text.setHexThis), ("rt.b64.setHexString", JustB64Text.setHexString),
            ("rt.b64.setHexOdd", JustB64Text.setHexOdd), ("rt.b64.setHexChars", JustB64Text.setHexChars),
            ("rt.fromAsync.mapFn", JustFromAsyncText.mapFn), ("rt.fromAsync.asyncMethod", JustFromAsyncText.asyncMethod),
            ("rt.fromAsync.syncMethod", JustFromAsyncText.syncMethod), ("rt.fromAsync.wrapNonObject", JustFromAsyncText.wrapNonObject),
        ]
        for (id, text) in rows {
            guard let c = jscCapturedTexts.first(where: { $0.id == id }) else { XCTFail("no probe \(id)"); continue }
            XCTAssertEqual(text.description, c.text, id)
            let got = Self.withContext { _, ctx, _ in
                _ = Self.eval(ctx, "")
                return Self.eval(ctx, c.src)
            }
            XCTAssertEqual(got, "THROW \(c.name): \(c.text)", id)
        }
        // every rt.b64 / rt.fromAsync probe is covered above
        let ids = Set(rows.map { $0.0 })
        for c in jscCapturedTexts where c.id.hasPrefix("rt.b64.") || c.id.hasPrefix("rt.fromAsync.") {
            if c.id == "rt.b64.toB64Detached" { continue }   // JustTAText.detached (BLT-13's text)
            XCTAssertTrue(ids.contains(c.id), "probe \(c.id) has no Swift text row")
        }
    }

    // MARK: Array.fromAsync

    func testFromAsyncTable() { table("fromasync") }

    /// Every ninth case again with the compiler passes off (each of borrow / fusion / escape / register form alone,
    /// then all), through `JustOptions.passes` (FIX-03: the env dictionary never reached the lowering before).
    func testFromAsyncPassesOff() {
        let cases = Self.lines("fromasync.cases.txt"), gold = Self.lines("fromasync.jsc.txt")
        for (name, passes) in JustPassesOff.configs {
            let o = JustPassesOff.options(passes)
            Self.withContext(options: o) { rt, _, _ in JustPassesOff.assertTookEffect(rt.heap, passes, name) }
            for i in stride(from: 0, to: cases.count, by: 9) {
                XCTAssertEqual(Self.runCase(cases[i], options: o), gold[i], "\(name): \(cases[i])")
            }
        }
    }

    /// Every case three more times in ONE runtime: no object or payload record outlives a round once the queue is
    /// drained and cycles are collected. The prelude's `fin` (JSON.stringify of per-call constructors' instances)
    /// runs as captured: FIX-02 releases a retired shape's enum cache (`Fix02Tests.testRetiredShapeEnumCacheFreed`).
    func testFromAsyncNoLeaks() {
        let cases = Self.lines("fromasync.cases.txt")
        Self.withContext { rt, ctx, _ in
            XCTAssertFalse(Self.eval(ctx, Self.read("misc02.prelude.js")).hasPrefix("THROW"))
            func run(_ c: String) { _ = Self.eval(ctx, "(function(){ var log = []; try { \(c)\n} catch (e) {} })()") }
            func settle() { _ = ctx.drainMicrotasks(); _ = rt.collectGarbage() }
            func round() { for c in cases { run(c) }; settle() }
            round()
            let live = rt.stats.liveObjects, pay = justPayloadLive
            round(); round()
            XCTAssertEqual(rt.stats.liveObjects, live)
            XCTAssertEqual(justPayloadLive, pay)
            if ProcessInfo.processInfo.environment["JUST_TRACE"] == "1" {     // which case leaks
                for (i, c) in cases.enumerated() {
                    run(c); settle(); let l0 = rt.stats.liveObjects, p0 = justPayloadLive
                    run(c); settle(); run(c); settle()
                    if rt.stats.liveObjects != l0 || justPayloadLive != p0 { print("LEAK [\(i + 1)] \(c)") }
                }
            }
        }
    }

    // MARK: Iteration protectors

    func testProtectorTable() { table("protector") }

    /// The barrier sits on the holders only: ordinary objects never get a guarded shape, and a fresh realm's
    /// protectors start intact; each guarded write clears exactly its realm's bits.
    func testProtectorBits() {
        Self.withContext { _, ctx, _ in
            let h = ctx.h
            XCTAssertTrue(justProtectorIntact(h, JustProtector.arrayIterator))
            XCTAssertTrue(justProtectorIntact(h, JustProtector.stringIterator))
            for i in [JustIntrinsic.arrayProto, .stringProto, .arrayIteratorProto, .stringIteratorProto, .iteratorProto] {
                let o = justIntrinsicObject(h, i)!
                XCTAssertNotEqual(o.pointee.shape.pointee.flags & JustShapeFlags.guarded, 0, "\(i)")
            }
            _ = Self.eval(ctx, "var o = {next: 1}; o.next = 2; Array.prototype.foo = 1; delete Array.prototype.foo; [].foo")
            XCTAssertTrue(justProtectorIntact(h, JustProtector.arrayIterator))
            let o = Self.eval(ctx, "Object.getPrototypeOf(''[Symbol.iterator]()).next = function(){ return {done: true} }; 1")
            XCTAssertEqual(o, "1")
            XCTAssertTrue(justProtectorIntact(h, JustProtector.arrayIterator))
            XCTAssertFalse(justProtectorIntact(h, JustProtector.stringIterator))
            _ = Self.eval(ctx, "Array.prototype[Symbol.iterator] = Array.prototype[Symbol.iterator]")
            XCTAssertFalse(justProtectorIntact(h, JustProtector.arrayIterator))
            XCTAssertEqual(Self.eval(ctx, "var s = 0; for (var x of [1, 2]) s += x; s"), "3")
        }
    }
}

final class Misc02PrintBox { var out: [String] = [] }
