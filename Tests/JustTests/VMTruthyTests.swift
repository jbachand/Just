import XCTest
@testable import Just

/// PERF-1 fold-in: the VM's `justTruthy` object arm honours IsHTMLDDA (CORE-24), so `document.all` is falsy for
/// `if`, `!`, `&&`, `||` and `?:` (jsc makeMasquerader(): `!!d` false, `d ? 1 : 2` is 2, `d || 3` is 3).
final class VMTruthyTests: XCTestCase {
    func testHTMLDDAIsFalsyInTheVM() {
        let rt = JustRuntime(); defer { rt.teardown() }
        let ctx = rt.newContext()
        let h = rt.heap
        var info = JustClassInfo(); info.flags = []
        let cls = justRegisterHostClass(h, info)
        let d = justNewHostObject(h, class: cls, proto: justIntrinsicObject(h, .objectProto)!, payload: nil, word: 0)
        justMarkHTMLDDA(d.objPtr)
        ctx.set(ctx.global, "d", d)
        let plain = justNewHostObject(h, class: cls, proto: justIntrinsicObject(h, .objectProto)!, payload: nil, word: 0)
        ctx.set(ctx.global, "p", plain)
        func run(_ src: String) -> String {
            let v = ctx.eval(source: src, filename: "t.js"); defer { ctx.release(v) }
            if v.isException { let e = ctx.takeException(); defer { ctx.release(e) }; return "!" + (ctx.string(of: e) ?? "?") }
            return ctx.string(of: v) ?? "?"
        }
        XCTAssertEqual(run("d ? 1 : 2"), "2")
        XCTAssertEqual(run("!d ? 1 : 2"), "1")
        XCTAssertEqual(run("var r = 0; if (d) r = 1; else r = 2; r"), "2")
        XCTAssertEqual(run("(d && 1) === d ? 5 : 6"), "5")
        XCTAssertEqual(run("d || 3"), "3")
        XCTAssertEqual(run("var n = 0; while (d) { n++; break } n"), "0")
        XCTAssertEqual(run("p ? 1 : 2"), "1")                       // other host objects stay truthy
        XCTAssertEqual(run("!p ? 1 : 2"), "2")
    }
}
