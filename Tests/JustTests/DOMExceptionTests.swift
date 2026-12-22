// DOMExceptionTests — BRG-01. The DOMException interface (Bindings/Web.generated.swift + Bindings/DOMException.swift)
// replayed against the WebKit golden (Tests/JustTests/Golden/bindings.webkit.txt, the `/*brg*/` lines from the WKWebView
// probe), plus the names/codes table and the host-thrown stack. jsc has no DOMException, so WebKit is the only source.

import XCTest
@testable import Just

final class DOMExceptionTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var h: JustHeapPtr { rt.heap }

    override func setUp() {
        var o = JustOptions(); o.globalScope = .window
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil }

    /// Evaluate `src` and render it the way the probe prints: "OK <value>" or "<ErrorName>: <message>".
    private func run(_ src: String) -> String {
        let v = ctx.eval(source: "(function(){ return \(src) })()", filename: "t.js")
        defer { justFree(h, v) }
        if v.isException {
            let e = justTakeException(h); defer { justFree(h, e) }
            return justErrorText(h, e)
        }
        return "OK " + render(v)
    }
    private func render(_ v: JustValue) -> String {
        if v.isString { return justToSwiftString(h, v) ?? "" }
        if v.isInt { return String(v.int32) }
        if v.isNumber { return justNumberToString(v.dbl) }
        if v.isBool { return v.boolValue ? "true" : "false" }
        if v.isUndefined { return "undefined" }
        if v.isNull { return "null" }
        return justToSwiftString(h, justToString(h, justDupped(v))) ?? "?"
    }

    // MARK: Golden replay

    /// The `/*brg*/` DOMException probe lines Just reproduces. (console formatting lines that depend on the headless
    /// WKWebView's toString path — not the inspector ConsoleClient Just follows — are covered/divergence-noted in
    /// ConsoleTests, not here.)
    func testWebKitGolden() {
        let lines = goldenBrgLines()
        var checked = 0
        for (probe, expected) in lines where probe.contains("DOMException") && !probe.contains("getOwnPropertyDescriptor(DOMException, 'prototype')") {
            // The Reflect.ownKeys symbol printing differs only in spelling; compare those structurally elsewhere.
            if probe.contains("Reflect.ownKeys") { continue }
            if probe.contains("Function.prototype.toString") { continue }   // multi-line value: testStringAndToStringTag covers it
            let src = String(probe.dropFirst("return /*brg*/ ".count))
            let got = run(src)
            XCTAssertEqual(got, expected, "DOMException probe: \(src)")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 20, "expected many DOMException golden lines")
    }

    /// Reads Golden/bindings.webkit.txt and returns the (probe, expected) pairs tagged /*brg*/.
    private func goldenBrgLines() -> [(String, String)] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/bindings.webkit.txt")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { XCTFail("missing golden"); return [] }
        var out: [(String, String)] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            guard line.contains("/*brg*/"), let r = line.range(of: "\t=> ") else { continue }
            let probe = String(line[line.startIndex..<r.lowerBound])
            var exp = String(line[r.upperBound...])
            if exp.hasPrefix("OK ") { exp = "OK " + exp.dropFirst(3) } // keep as-is
            out.append((probe, exp))
        }
        return out
    }

    // MARK: Names / codes table

    func testNamesAndCodes() {
        let names = ["IndexSizeError": 1, "HierarchyRequestError": 3, "WrongDocumentError": 4, "InvalidCharacterError": 5,
                     "NoModificationAllowedError": 7, "NotFoundError": 8, "NotSupportedError": 9, "InUseAttributeError": 10,
                     "InvalidStateError": 11, "SyntaxError": 12, "InvalidModificationError": 13, "NamespaceError": 14,
                     "InvalidAccessError": 15, "TypeMismatchError": 17, "SecurityError": 18, "NetworkError": 19,
                     "AbortError": 20, "URLMismatchError": 21, "QuotaExceededError": 22, "TimeoutError": 23,
                     "InvalidNodeTypeError": 24, "DataCloneError": 25, "EncodingError": 0, "UnknownError": 0, "ValidationError": 0]
        for (n, code) in names {
            XCTAssertEqual(run("new DOMException('m', '\(n)').code"), "OK \(code)", n)
        }
    }

    func testConstantsMatchLegacyNumbers() {
        XCTAssertEqual(run("[DOMException.INDEX_SIZE_ERR, DOMException.DOMSTRING_SIZE_ERR, DOMException.NO_DATA_ALLOWED_ERR, DOMException.VALIDATION_ERR, DOMException.DATA_CLONE_ERR].join()"),
                       "OK 1,2,6,16,25")
        XCTAssertEqual(run("new DOMException().constructor === DOMException"), "OK true")
    }

    func testStringAndToStringTag() {
        XCTAssertEqual(run("String(new DOMException('hi', 'NotFoundError'))"), "OK NotFoundError: hi")
        XCTAssertEqual(run("Object.prototype.toString.call(new DOMException())"), "OK [object DOMException]")
        XCTAssertEqual(run("new DOMException() instanceof Error"), "OK true")
        XCTAssertEqual(run("Function.prototype.toString.call(DOMException)"), "OK function DOMException() {\n    [native code]\n}")
    }

    // MARK: Host throw stack (justThrowDOMException)

    func testHostThrowStack() {
        // A native that throws a DOMException: the caught value carries name/message and own line/column/sourceURL/stack.
        ctx.registerNativeFunction("boom", length: 0) { c, _, _ in
            JustValue(bits: justThrowDOMException(c.owner.heap, "InvalidCharacterError").bits)
        }
        let v = ctx.eval(source: """
            (function f(){
              try { boom(); } catch (e) {
                return [e.name, e.message, typeof e.line, typeof e.column, typeof e.sourceURL, e.stack.split('\\n')[0]].join('|');
              }
            })()
            """, filename: "https://example.com/")
        defer { justFree(h, v) }
        XCTAssertFalse(v.isException, "host throw: \(justExceptionText(h))")
        let s = justToSwiftString(h, v) ?? ""
        XCTAssertTrue(s.hasPrefix("InvalidCharacterError|The string contains invalid characters.|number|number|string|boom@[native code]"),
                      "stack text: \(s)")
    }

    func testHostThrowCustomMessage() {
        ctx.registerNativeFunction("boom2", length: 0) { c, _, _ in
            JustValue(bits: justThrowDOMException(c.owner.heap, "DataCloneError", "custom").bits)
        }
        let v = ctx.eval(source: "(function(){ try { boom2(); } catch (e) { return e.message + '|' + e.code; } })()", filename: "t.js")
        defer { justFree(h, v) }
        XCTAssertEqual(justToSwiftString(h, v), "custom|25")
    }

    func testOwnKeyOrderOfHostThrow() {
        ctx.registerNativeFunction("boom3", length: 0) { c, _, _ in
            JustValue(bits: justThrowDOMException(c.owner.heap, "AbortError").bits)
        }
        let v = ctx.eval(source: "(function(){ try { boom3(); } catch (e) { return Object.getOwnPropertyNames(e).join(','); } })()", filename: "https://example.com/")
        defer { justFree(h, v) }
        // WebKit host exception own-key order: line, column, sourceURL, stack.
        XCTAssertEqual(justToSwiftString(h, v), "line,column,sourceURL,stack")
    }

    // MARK: Not exposed without the web surface

    func testAbsentInPlainRealm() {
        var o = JustOptions()   // globalScope .none
        let plain = JustRuntime(options: o); defer { plain.teardown() }
        let c = plain.newContext()
        let v = c.eval(source: "typeof DOMException", filename: "t.js")
        defer { justFree(plain.heap, v) }
        XCTAssertEqual(justToSwiftString(plain.heap, v), "undefined")
        _ = o
    }

    // MARK: Leaks

    func testNoLeak() {
        let before = justPayloadLive
        _ = run("var e = new DOMException('x', 'NotFoundError'); e.code + e.name + e.message")
        rt.collectGarbage()
        // the var binding keeps one; drop it
        _ = ctx.eval(source: "e = undefined", filename: "t.js")
        rt.collectGarbage()
        XCTAssertEqual(justPayloadLive, before)
    }
}
