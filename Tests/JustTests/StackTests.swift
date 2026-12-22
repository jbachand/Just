// StackTests.swift — CORE-09 (Runtime/Stack.swift): stack capture at throw / construction, the lazy JSC-format
// `Error.stack`, own line/column/sourceURL, native frames, strict tail calls, Error.captureStackTrace, stackTraceLimit.
//
// jscTable: every expected value was captured from the system jsc
// (/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc pre.js s.js post.js, the case in s.js):
//   pre.js  = var each = Array.prototype.forEach.bind([0]); var thrower = Array.prototype.reduce.bind([]);
//             var cst = Error.captureStackTrace;
//             var mkerr = Error;
//   post.js = print(JSON.stringify(String(R)))
// Here the same globals are natives of the same names: `each` = a host "forEach" calling its argument, `parse` = a host
// "parse" throwing SyntaxError, `cst` = justErrorCaptureStackTraceFn, `mkerr` = a host "Error" that builds an Error and
// calls justErrorCaptureStack (BLT-04's hook).

import XCTest
@testable import Just

final class StackTests: XCTestCase {
    var rt: JustRuntime!
    var ctx: JustContext!
    var h: JustHeapPtr { ctx.h }

    override func setUp() {
        rt = JustRuntime(); ctx = rt.newContext()
        let each = ctx.makeFunction(name: "forEach", length: 1) { c, _, a in
            let r = c.call(a[0], this: c.undefined, args: [c.number(0), c.number(0)])
            if r.isException { return r }
            c.release(r); return c.undefined
        }
        ctx.set(ctx.global, "each", each)
        let thrower = ctx.makeFunction(name: "reduce", length: 1) { c, _, _ in c.throwTypeError("Reduce of empty array with no initial value") }
        ctx.set(ctx.global, "thrower", thrower)
        let mk = ctx.makeFunction(name: "Error", length: 1) { c, _, a in
            let e = justNewError(c.h, .error, message: c.retain(a[0]))
            justErrorCaptureStack(c.h, e)
            return e
        }
        ctx.set(ctx.global, "mkerr", mk)
        let cst = justNewNative(h, justErrorCaptureStackTraceFn, name: justAtom(h, "captureStackTrace"), length: 2)
        ctx.set(ctx.global, "cst", cst)
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    /// Runs `src` as s.js; returns String(R) (or "THROW <text>").
    private func run(_ src: String, file: String = "s.js") -> String {
        let v = ctx.eval(source: src, filename: file)
        defer { ctx.release(v) }
        if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "THROW " + (ctx.string(of: e) ?? "?") }
        let r = ctx.get(ctx.global, "R")
        defer { ctx.release(r) }
        return ctx.string(of: r) ?? "?"
    }

    static let jscTable: [(String, String)] = [
        ("function a(){ return b() }\nfunction b(){ return c() }\nfunction c(){ var u; return u.x }\nvar R; try { a() } catch(e) { R = e.stack }",
         "c@s.js:3:30\nb@s.js:2:23\na@s.js:1:23\nglobal code@s.js:4:15"),
        ("var R; try { var u; u.x } catch(e) { R = e.line * 1000 + e.column }",
         "1022"),
        ("var R; try {\n  null.x } catch(e) { R = e.line * 1000 + e.column }",
         "2007"),
        ("var R; try { (function(){ \"use strict\"; function g(){ var u; return u.y } function h(){ return g() } return h() })() } catch(e) { R = e.stack }",
         "g@s.js:1:70\nglobal code@s.js:1:115"),
        ("var R; try { (function(){ \"use strict\"; function g(){ var u; return u.y } function h(){ try { return g() } catch(x) { throw x } } return h() })() } catch(e) { R = e.stack }",
         "g@s.js:1:70\nh@s.js:1:103\nglobal code@s.js:1:144"),
        ("var R; function* gen(){ var u; yield 1; u.z } var it = gen(); it.next(); try { it.next() } catch(e) { R = e.stack }",
         "gen@s.js:1:42\nglobal code@s.js:1:87"),
        ("var R; try { undefinedVar } catch(e) { R = e.stack }",
         "global code@s.js:1:26"),
        ("var R; var an = function(){ var u; u.q }; try { an() } catch(e) { R = e.stack }",
         "an@s.js:1:37\nglobal code@s.js:1:51"),
        ("var R; try { (() => { var u; u.q })() } catch(e) { R = e.stack }",
         "@s.js:1:31\nglobal code@s.js:1:36"),
        ("var R; function rec(n){ if (n == 0) { var u; u.q } rec(n-1) } try { rec(150) } catch(e) { R = e.stack }",
         "rec@s.js:1:47\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55\nrec@s.js:1:55"),
        ("var R; function inf(){ inf() } try { inf() } catch(e) { R = e.stack }",
         "inf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27\ninf@s.js:1:27"),
        ("var R; try { each(function g(){ var u; u.x }) } catch(e) { R = e.stack }",
         "g@s.js:1:41\nforEach@[native code]\nglobal code@s.js:1:18"),
        ("var R; try { thrower() } catch(e) { R = e.stack }",
         "reduce@[native code]\nglobal code@s.js:1:21"),
        ("var R; function k(){ each(function(){ thrower() }) } try { k() } catch(e) { R = e.stack }",
         "reduce@[native code]\n@s.js:1:46\nforEach@[native code]\nk@s.js:1:26\nglobal code@s.js:1:61"),
        ("var R; try { each(function(){ (function(){ var u; u.x })() }) } catch(e) { R = e.line * 1000 + e.column }",
         "1052"),
        ("var R; try { thrower() } catch(e) { R = e.line * 1000 + e.column }",
         "1021"),
        ("var R; var o = {}; cst(o); R = o.stack",
         "global code@s.js:1:23"),
        ("var R; function d(){ var o = {}; cst(o, d); return o.stack } function e2(){ return d() } R = e2()",
         "e2@s.js:1:85\nglobal code@s.js:1:96"),
        ("var R; function d(){ var o = {}; cst(o, e2); return o.stack } function e2(){ return d() } R = e2()",
         "global code@s.js:1:97"),
        ("var R; function d(){ var o = {}; cst(o, function(){}); return o.stack } R = d()",
         ""),
        ("var R; function f(){ return mkerr(1) } R = f().stack",
         "f@s.js:1:34\nglobal code@s.js:1:45"),
        ("var R; function f(){ return mkerr(1) } var e = f(); R = e.line * 1000 + e.column",
         "1034"),
        ("var R; var e; try { var u; u.x } catch(x) { e = x } try { throw e } catch(x) { R = x.stack }",
         "global code@s.js:1:29"),
        ("var R; function f(){ var e = mkerr(1); return e } function g(){ throw f() } try { g() } catch(x) { R = x.stack }",
         "f@s.js:1:35\ng@s.js:1:72\nglobal code@s.js:1:84"),
        ("var R; try { (function(){ \"use strict\"; function g(){ var u; return u.y } return each(g) })() } catch(e) { R = e.stack }",
         "g@s.js:1:70\nforEach@[native code]\nglobal code@s.js:1:92"),
    ]

    func testJscTable() {
        for (src, want) in Self.jscTable {
            tearDown(); setUp()                       // a fresh runtime per case
            XCTAssertEqual(run(src), want, src)
        }
    }

    /// Own keys after a throw: message, line, column, sourceURL, stack, all W|C (not enumerable); lazy until touched.
    func testOwnKeysAndLaziness() {
        let v = ctx.eval(source: "var E; try { var u; u.x } catch (e) { E = e }", filename: "k.js")
        ctx.release(v)
        let e = ctx.get(ctx.global, "E")
        defer { ctx.release(e) }
        XCTAssertTrue(ctx.isError(e))
        let o = e.objPtr
        XCTAssertNotEqual(o.pointee.flags & JustObjFlags.membersPending, 0, "pending before any touch")
        XCTAssertGreaterThan(o.pointee.a, justStackDone, "frames captured, not formatted")
        let props = ctx.ownProperties(e)
        XCTAssertEqual(props.map { $0.name }, ["message", "line", "column", "sourceURL", "stack"])
        XCTAssertEqual(justErrorStackText(h, e), "global code@k.js:1:22")
        XCTAssertEqual(o.pointee.flags & JustObjFlags.membersPending, 0)
        XCTAssertEqual(o.pointee.shape.pointee.flags & JustShapeFlags.hasLazy, 0)
        XCTAssertEqual(o.pointee.a, justStackDone)
        XCTAssertEqual(ctx.ownProperties(e).map { $0.flags }, [3, 3, 3, 3, 3])
        let url = ctx.get(e, "sourceURL"); defer { ctx.release(url) }
        XCTAssertEqual(ctx.string(of: url), "k.js")
        let line = ctx.get(e, "line"), col = ctx.get(e, "column")
        XCTAssertEqual(ctx.toDouble(line), 1); XCTAssertEqual(ctx.toDouble(col), 22)
    }

    /// (Expected texts in the tests below: jsc, same sources, file names and Error.stackTraceLimit.)
    /// Two errors on one shape: the materialized one must not make an IC read the pending one's placeholder.
    func testSharedShapeIC() {
        let src = "function f(){ var u; u.x } function s(e){ return e.stack }\n" +
                  "var a, b; try { f() } catch (e) { a = e } try { f() } catch (e) { b = e }\n" +
                  "var R = s(a); R = s(b)"
        XCTAssertEqual(run(src), "f@s.js:1:23\nglobal code@s.js:2:50")
    }

    /// No URL (a placeholder filename): `name@` lines, no sourceURL key.
    func testNoURL() {
        let v = ctx.eval(source: "var E; function f(){ var u; u.x } try { f() } catch (e) { E = e }", filename: "<input>")
        ctx.release(v)
        let e = ctx.get(ctx.global, "E"); defer { ctx.release(e) }
        XCTAssertEqual(ctx.ownProperties(e).map { $0.name }, ["message", "line", "column", "stack"])
        XCTAssertEqual(justErrorStackText(h, e), "f@\nglobal code@")
    }

    /// URLs print without query / fragment (JSC sourceURLStripped).
    func testURLStripped() {
        XCTAssertEqual(run("var R; try { var u; u.x } catch (e) { R = e.stack }", file: "https://a.b/x.js?v=1#h"),
                       "global code@https://a.b/x.js:1:22")
    }

    /// Error.stackTraceLimit on %Error%: 2 frames; 0 / deleted: no stack at all.
    func testStackTraceLimit() {
        let ctor = ctx.makeObject()
        let r = h.pointee.realm
        let slot = r.pointee.intrinsics + Int(JustIntrinsic.errorCtor.rawValue)
        let saved = slot.pointee
        slot.pointee = ctx.retain(ctor)
        defer { justFree(h, slot.pointee); slot.pointee = saved; ctx.release(ctor) }
        let src = "function a(){ b() } function b(){ c() } function c(){ var u; u.x } var R; try { a() } catch (e) { R = e.stack }"
        ctx.set(ctor, "stackTraceLimit", ctx.number(2))
        XCTAssertEqual(run(src), "c@s.js:1:63\nb@s.js:1:36")
        ctx.set(ctor, "stackTraceLimit", ctx.number(2.7))
        XCTAssertEqual(run(src), "c@s.js:1:63\nb@s.js:1:36")
        ctx.set(ctor, "stackTraceLimit", ctx.number(0))
        XCTAssertEqual(run(src), "undefined")
        ctx.set(ctor, "stackTraceLimit", ctx.string("x"))
        XCTAssertEqual(run(src), "undefined")
        XCTAssertTrue(ctx.delete(ctor, "stackTraceLimit"))
        let v = ctx.eval(source: "var E; try { var u; u.x } catch (e) { E = e }", filename: "s.js"); ctx.release(v)
        let e = ctx.get(ctx.global, "E"); defer { ctx.release(e) }
        XCTAssertEqual(ctx.ownProperties(e).map { $0.name }, ["message"])
    }

    /// captureStackTrace(non-object): JSC's TypeError (captured text).
    func testCaptureStackTraceNotObject() {
        let want = jscCapturedTexts.first { $0.id == "rt.captureStackTraceNotObject" }!
        XCTAssertEqual(run("var R; try { cst(1) } catch (e) { R = e.message }"), want.text)
    }

    /// Writes, deletes and defines on a pending error materialize first and then apply.
    func testPendingWritesDeletes() {
        XCTAssertEqual(run("var R; try { var u; u.x } catch (e) { e.stack = 5; R = e.stack }"), "5")
        let v = ctx.eval(source: "var E; try { var u; u.x } catch (e) { E = e }", filename: "s.js"); ctx.release(v)
        let e = ctx.get(ctx.global, "E"); defer { ctx.release(e) }
        XCTAssertTrue(ctx.delete(e, "stack"))
        XCTAssertEqual(ctx.ownProperties(e).map { $0.name }, ["message", "line", "column", "sourceURL"])
        XCTAssertTrue(ctx.define(e, "line", ctx.number(9)))
        let l = ctx.get(e, "line"); XCTAssertEqual(ctx.toDouble(l), 9); ctx.release(l)
    }

    /// An error never touched is freed with its record (no leak, no crash); live objects return to the baseline.
    func testUnmaterializedFreed() {
        let before = h.pointee.liveObjects
        for _ in 0..<50 {
            let v = ctx.eval(source: "try { (function f(){ var u; u.x })() } catch (e) { }", filename: "s.js")
            ctx.release(v)
        }
        XCTAssertLessThanOrEqual(h.pointee.liveObjects, before + 2)
    }

    /// Errors made by the host outside any script: no frames, no stack.
    func testHostThrowNoFrames() {
        let e = justNewError(h, .typeError, message: ctx.string("m"))
        justErrorCaptureStack(h, e)
        XCTAssertEqual(e.objPtr.pointee.a, justStackDone)
        XCTAssertEqual(ctx.ownProperties(e).map { $0.name }, ["message"])
        ctx.release(e)
    }
}
