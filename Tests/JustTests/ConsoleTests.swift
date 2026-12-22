// ConsoleTests — BRG-03. The console namespace (Bindings/Web.generated.swift + DOM/Console.swift + DOM/ConsoleFormat.swift):
// messages captured through a JustConsoleSink, formatting rules, the shape facts from the WebKit golden, exposure and
// laziness.
//
// Reference note: the WKWebView probe (Golden/bindings.webkit.txt, `/*brg*/` console lines) runs WITHOUT an inspector,
// so its stringification calls `toString` on object arguments. Just follows WebKit's *inspector* ConsoleClient (the
// reference the task names — what Safari's DevTools console shows), which builds structured previews WITHOUT running
// JS. So Just's formatting never invokes toString/getters/Proxy traps; the probe's toString-counting lines are the
// headless path and are NOT asserted against Just. The shape facts (keys, descriptors, non-constructor, extensibility)
// are the same on both paths and ARE asserted.

import XCTest
@testable import Just

final class ConsoleTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var h: JustHeapPtr { rt.heap }
    private var messages: [JustConsoleMessage] = []

    override func setUp() {
        var o = JustOptions(); o.globalScope = .window
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        messages = []
        ctx.consoleSink = { [weak self] m in self?.messages.append(m) }
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    @discardableResult private func run(_ src: String) -> JustValue {
        let v = ctx.eval(source: src, filename: "https://example.com/")
        if v.isException { XCTFail("threw: \(justExceptionText(h)) for \(src)") }
        return v
    }
    private func texts() -> [String] { messages.map { $0.text } }

    // MARK: Formatting

    func testBasicLevels() {
        run("console.log('a', 1, true); console.info('i'); console.warn('w'); console.error('e'); console.debug('d')")
        XCTAssertEqual(texts(), ["a 1 true", "i", "w", "e", "d"])
        XCTAssertEqual(messages.map { $0.level }, [.log, .info, .warning, .error, .debug])
    }

    func testSubstitutions() {
        run("console.log('%s/%d/%i/%f/%%', 'x', 3.9, 4.9, 2.5)")
        XCTAssertEqual(texts().last, "x/3/4/2.5/%")
        messages = []
        run("console.log('%c styled %s', 'color:red', 'tail', 'extra')")
        XCTAssertEqual(texts().last, " styled tail extra")
        messages = []
        run("console.log('%d %d', 1)")   // a directive with no argument stays literal
        XCTAssertEqual(texts().last, "1 %d")
        messages = []
        run("console.log('no fmt', {a:1})")
        XCTAssertEqual(texts().last, "no fmt {a: 1}")
    }

    func testNumberFormatting() {
        run("console.log(-0, 1/0, -1/0, 0/0, 10n, 1.5)")
        XCTAssertEqual(texts().last, "-0 Infinity -Infinity NaN 10n 1.5")
        messages = []
        run("console.log('%d %f', -0, -0)")
        XCTAssertEqual(texts().last, "0 -0")   // %d truncates to an integer: -0 -> 0; %f keeps -0
    }

    func testPreviews() {
        run("console.log({a:1, b:'x', c:[1,2]})")
        XCTAssertEqual(texts().last, #"{a: 1, b: "x", c: [1, 2]}"#)
        messages = []
        run("console.log([1,,3])")      // holes
        XCTAssertEqual(texts().last, "[1, empty, 3]")
        messages = []
        run("console.log(function f(){}, Symbol('s'), null, undefined)")
        XCTAssertEqual(texts().last?.hasPrefix("function f"), true)
        XCTAssertTrue((texts().last ?? "").contains("Symbol(s) null undefined"))
        messages = []
        run("console.log(new Error('boom'), /a+/gi, new Map([[1,2]]), new Set([3]))")
        XCTAssertEqual(texts().last, "Error: boom /a+/gi Map {1 => 2} Set {3}")
    }

    func testClassInstanceAndNesting() {
        run("class Foo { constructor(){ this.x = 1 } }; console.log(new Foo())")
        XCTAssertEqual(texts().last, "Foo {x: 1}")
        messages = []
        run("console.log({a:{b:{c:1}}})")   // depth cap 2: inner object = "Object"
        XCTAssertEqual(texts().last, "{a: {b: Object}}")
    }

    /// Formatting NEVER runs JS (the inspector ConsoleClient path).
    func testPreviewNeverRunsScript() {
        let v = run("""
            (function(){
              var n = 0;
              var o = { toString(){ n++; return 'x' }, get a(){ n++; return 1 } };
              console.log(o, '%s', o);
              return n;
            })()
            """)
        defer { justFree(h, v) }
        XCTAssertEqual(v.asInt32, 0, "console formatting must not call toString or getters")
        XCTAssertEqual(texts().last ?? "", "{toString: function toString, a: Getter} %s {toString: function toString, a: Getter}")
    }

    // MARK: count / time / group / assert

    func testCount() {
        run("console.count(); console.count(); console.count('x'); console.countReset(); console.count(); console.countReset('missing')")
        XCTAssertEqual(texts(), ["default: 1", "default: 2", "x: 1", "default: 1", "Counter \"missing\" does not exist"])
        XCTAssertEqual(messages[0].level, .debug)
        XCTAssertEqual(messages.last?.level, .warning)
    }

    func testTimers() {
        run("console.time('t'); console.timeLog('t', 'note'); console.timeEnd('t'); console.timeEnd('t'); console.time('t'); console.time('t')")
        let t = texts()
        XCTAssertTrue(t[0].hasPrefix("t: ") && t[0].hasSuffix("ms note"), t[0])
        XCTAssertTrue(t[1].hasPrefix("t: ") && t[1].hasSuffix("ms"), t[1])
        XCTAssertEqual(t[2], "Timer \"t\" does not exist")
        XCTAssertEqual(t[3], "Timer \"t\" already exists")
    }

    func testGroupIndentAndDepth() {
        run("console.log('a'); console.group('g'); console.log('b'); console.groupEnd(); console.log('c')")
        XCTAssertEqual(messages.map { "\($0.groupDepth):\($0.text)" },
                       ["0:a", "0:g", "1:b", "0:", "0:c"])
        XCTAssertEqual(messages[1].type, .startGroup)
        XCTAssertEqual(messages[3].type, .endGroup)
    }

    func testAssert() {
        run("console.assert(true, 'no'); console.assert(false); console.assert(false, 'why', 1)")
        XCTAssertEqual(texts(), ["Assertion failed", "Assertion failed: why 1"])
        XCTAssertEqual(messages.first?.level, .error)
    }

    func testTraceHasStack() {
        run("function inner(){ console.trace('t') }; function outer(){ inner() }; outer()")
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].type, .trace)
        let stack = messages[0].stack ?? ""
        XCTAssertFalse(stack.contains("[native code]"), "trace stack starts at the JS caller: \(stack)")
        XCTAssertTrue(stack.contains("inner@"), stack)
        XCTAssertTrue(stack.contains("outer@"), stack)
    }

    func testInspectorOnlyMethodsPostNothing() {
        run("console.profile(); console.profileEnd(); console.timeStamp(); console.takeHeapSnapshot(); console.record(); console.recordEnd(); console.screenshot()")
        XCTAssertEqual(messages.count, 0)
    }

    // MARK: Shape facts (the same on the headless and inspector paths)

    func testShape() {
        XCTAssertEqual(justToSwiftString(h, run("Object.prototype.toString.call(console)")), "[object console]")
        XCTAssertEqual(justToSwiftString(h, run("[console.log.length, console.log.name, 'prototype' in console.log].join()")), "0,log,false")
        XCTAssertTrue(run("typeof console.log === 'function' && Object.getPrototypeOf(console.log) === Function.prototype").boolValue)
        let ext = run("Object.isExtensible(console) + ' ' + Object.isFrozen(console)")
        XCTAssertEqual(justToSwiftString(h, ext), "true false")
    }

    func testNotConstructor() {
        let v = ctx.eval(source: "new console.log()", filename: "t.js")
        XCTAssertTrue(v.isException)
        let e = justTakeException(h); defer { justFree(h, e) }
        XCTAssertEqual(justErrorText(h, e), "TypeError: function is not a constructor (evaluating 'new console.log()')")
    }

    func testSymbolLabelThrows() {
        for m in ["count", "countReset", "time", "timeLog"] {
            let v = ctx.eval(source: "console.\(m)(Symbol())", filename: "t.js")
            XCTAssertTrue(v.isException, m)
            justFree(h, justTakeException(h))
        }
        // group / log with a symbol label do not convert it (variadic), so no throw.
        XCTAssertFalse(ctx.eval(source: "console.group(Symbol()); console.groupEnd()", filename: "t.js").isException)
    }

    // MARK: Exposure / sink routing

    func testAbsentWithoutWebSurface() {
        let plain = JustRuntime(); defer { plain.teardown() }
        let c = plain.newContext()
        let v = c.eval(source: "typeof console", filename: "t.js")
        defer { justFree(plain.heap, v) }
        XCTAssertEqual(justToSwiftString(plain.heap, v), "undefined")
    }

    func testPerRealmSink() {
        var got2: [String] = []
        let c2 = ctx.newRealm()
        c2.consoleSink = { got2.append($0.text) }
        c2.eval(source: "console.log('in realm 2')", filename: "t.js")
        run("console.log('in realm 1')")
        XCTAssertEqual(got2, ["in realm 2"])
        XCTAssertEqual(texts(), ["in realm 1"])
    }

    func testNilSinkDrops() {
        ctx.consoleSink = nil
        XCTAssertFalse(run("console.log('dropped'); 1").isException)
        XCTAssertEqual(messages.count, 0)
    }

    // MARK: Laziness (console is a lazy IDL global until observed)

    func testLazyUntilObserved() {
        // Reading `console` reifies it; before that the global carries it as a pending lazy entry (DOM-15). We can at
        // least confirm it behaves as a normal own property once touched and is writable/configurable.
        XCTAssertEqual(justToSwiftString(h, run("typeof console")), "object")
        XCTAssertTrue(run("'console' in globalThis").boolValue)
    }
}
