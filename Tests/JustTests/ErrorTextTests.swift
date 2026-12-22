// ErrorTextTests — CORE-08: the throw API, Error objects, the JSC text table and the RegExp error mapping.
// Expected texts are never typed here: they come from Tests/JustTests/JscCapturedTexts.swift, generated from the
// real jsc by Scripts/just_jsc_texts.sh (probe ids in the comments of Runtime/ErrorText.swift).

import XCTest
@testable import Just

final class ErrorTextTests: XCTestCase {
    private func withHeap(_ body: (JustHeapPtr) -> Void) {
        var o = JustOptions()
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        body(h)
        justHeapDestroy(h)
    }
    private func cap(_ id: String) -> (name: String, text: String, src: String) {
        guard let r = jscCapturedTexts.first(where: { $0.id == id }) else { XCTFail("no probe \(id)"); return ("", "", "") }
        return (r.name, r.text, r.src)
    }
    private func message(_ h: JustHeapPtr, _ e: JustValue) -> String {
        let m = justGet(h, e.objPtr, JA.message)
        defer { justFree(h, m) }
        return m.isString ? justStringCellToSwift(m.strPtr) : "<no message>"
    }

    // MARK: the table

    func testEveryMessageHasAProbeAndMatchesTheCapture() {
        var seen = Set<String>()
        for row in jscCapturedTexts where !row.msg.isEmpty && !row.id.hasPrefix("re.") {
            guard let m = JustMsg.allCases.first(where: { "\($0)" == row.msg }) else { XCTFail("probe \(row.id): unknown JustMsg \(row.msg)"); continue }
            seen.insert(row.msg)
            let text = "\(justMsgText(m))"
            // The notAnObject / notAConstructor ids are the BASE of JSC's text; the captured text then carries the
            // source appender's " (evaluating '...')" tail.
            XCTAssertTrue(row.text == text || row.text.hasPrefix(text + " (evaluating '"),
                          "\(row.msg) [\(row.id)]: table \(text.debugDescription) vs jsc \(row.text.debugDescription)")
            XCTAssertEqual(justErrorTypeName(justMsgType(m)), row.name, "\(row.msg) [\(row.id)]: error type")
        }
        for m in JustMsg.allCases { XCTAssertTrue(seen.contains("\(m)"), "JustMsg.\(m) has no jsc probe") }
    }

    func testMsgIdsAreAppendOnly() {
        // The first ten are CORE-00's frozen order.
        let first: [JustMsg] = [.notAFunction, .notAnObject, .notAConstructor, .cannotConvertToObject, .readOnlyProperty,
                                .notExtensible, .nonConfigurable, .stackOverflow, .outOfMemory, .invalidArrayLength]
        for (i, m) in first.enumerated() { XCTAssertEqual(Int(m.rawValue), i) }
        XCTAssertEqual(JustMsg.deleteFailed.rawValue, 10)
        for (i, m) in JustMsg.allCases.enumerated() { XCTAssertEqual(Int(m.rawValue), i) }
    }

    // MARK: throw API and Error objects

    func testThrowBuildsARealErrorObject() {
        withHeap { h in
            for m in JustMsg.allCases {
                let t = justMsgType(m)
                let r = justThrow(h, t, m)
                XCTAssertTrue(justIsExc(r)); XCTAssertTrue(justHasException(h))
                let e = justTakeException(h)
                XCTAssertFalse(justHasException(h))
                XCTAssertTrue(justIsError(e))
                XCTAssertEqual(justErrorType(e), t)
                XCTAssertEqual(message(h, e), "\(justMsgText(m))")
                justFree(h, e)
            }
        }
    }

    func testThrowReplacesAPendingException() {
        withHeap { h in
            _ = justThrow(h, .typeError, "first")
            _ = justThrow(h, .rangeError, "second")
            let e = justTakeException(h)
            XCTAssertEqual(justErrorType(e), .rangeError); XCTAssertEqual(message(h, e), "second")
            justFree(h, e)
        }
    }

    func testMessageIsNonEnumerableWritableConfigurableAndNoOwnName() {
        withHeap { h in
            _ = justThrow(h, .typeError, "boom")
            let e = justTakeException(h)
            var d = JustPropDesc()
            XCTAssertEqual(justGetOwn(h, e.objPtr, JA.message, &d), 1)
            XCTAssertEqual(d.flags & JP.cwe, JP.wc)                                   // W|C, not enumerable
            justFree(h, d.value)
            XCTAssertEqual(justGetOwn(h, e.objPtr, JA.name, nil), 0)                  // name is inherited
            justFree(h, e)
        }
    }

    func testAggregateErrorAndCause() {
        withHeap { h in
            let errs = justNewObjectValue(h, proto: nil)
            let a = justNewAggregateError(h, errors: errs, message: .undefined)
            XCTAssertEqual(justErrorType(a), .aggregateError)
            XCTAssertEqual(justGetOwn(h, a.objPtr, JA.message, nil), 0)               // JSC: no own message when undefined
            var d = JustPropDesc()
            XCTAssertEqual(justGetOwn(h, a.objPtr, justAtom(h, "errors"), &d), 1)
            XCTAssertEqual(d.flags & JP.cwe, JP.wc)
            XCTAssertTrue(d.value.isObj)
            justFree(h, d.value)
            justInstallErrorCause(h, a, cause: .int(3))
            XCTAssertEqual(justGetOwn(h, a.objPtr, justAtom(h, "cause"), &d), 1)
            XCTAssertEqual(d.flags & JP.cwe, JP.wc)
            XCTAssertEqual(d.value.bits, JustValue.int(3).bits)
            justFree(h, a)
        }
    }

    func testErrorTextOfAnError() {
        withHeap { h in
            _ = justThrow(h, .rangeError, .invalidArrayLength)
            XCTAssertEqual(justExceptionText(h), "RangeError: \(cap("rt.invalidArrayLength").text)")
        }
    }

    // MARK: dynamic texts vs the capture

    func testNamedTexts() {
        XCTAssertEqual(justJscCantFindVariableText("foo"), cap("tmpl.cantFind").text)
        XCTAssertEqual(justJscTDZText("y"), cap("tmpl.tdzName").text)
        XCTAssertEqual(justJscTDZText("Q"), cap("tmpl.tdzClass").text)
        XCTAssertEqual(justJscClassCallText("A2"), cap("tmpl.classCtorCall").text)
        XCTAssertEqual(justJscDestructureText("a"), cap("tmpl.destructProp").text)
        XCTAssertEqual(justJscJSONParseText("Unexpected EOF"), cap("tmpl.jsonParseEnd").text)
        XCTAssertEqual(justJscJSONParseText("Unexpected identifier \"x\""), cap("tmpl.jsonParseTok").text)
        XCTAssertEqual(justJscJSONParseText("Expected '}'"), cap("rt.jsonParse").text)
        withHeap { h in
            _ = justThrowCantFindVariable(h, "foo")
            XCTAssertEqual(justExceptionText(h), "ReferenceError: \(cap("tmpl.cantFind").text)")
            _ = justThrowTDZ(h, "x")
            XCTAssertEqual(justExceptionText(h), "ReferenceError: \(cap("rt.tdz").text)")
        }
    }

    /// An instance whose prototype's `constructor.name` is `cls` (what JSC's calculatedClassName reads).
    private func instance(_ h: JustHeapPtr, class cls: String) -> JustValue {
        let proto = justNewObject(h, proto: nil)
        let ctor = justNewObject(h, proto: nil)
        justSetOwn(h, ctor, JA.name, justNewString(h, cls), flags: UInt8(JP.wc))
        justSetOwn(h, proto, JA.constructor, .obj(ctor), flags: UInt8(JP.wc))
        let o = justNewObject(h, proto: proto)
        justFree(h, .obj(proto))
        return .obj(o)
    }

    func testNotFunctionNotObjectNotConstructorTexts() {
        withHeap { h in
            let obj = instance(h, class: "Object"), arr = instance(h, class: "Array")
            defer { justFree(h, obj); justFree(h, arr) }
            let str = justNewString(h, "s"); defer { justFree(h, str) }
            func nf(_ id: String, _ v: JustValue) {
                let c = cap(id)
                // src is a function body such as "(function(){ var f=1; f() })()": the span is the call text.
                let span = id == "tmpl.notFunction" ? "o.f(1, 2)" : (id == "tmpl.notFunctionIdx" ? "o['a b']()" : "f()")
                let callee = justJscFunctionCallBase(span)!
                XCTAssertEqual(justJscSourceAppended(kind: .notAFunction, baseMessage: "", display: justJscDisplayValue(h, v), span: span),
                               c.text, id)
                XCTAssertTrue(c.text.hasPrefix(callee + " is not a function."), id)
            }
            nf("tmpl.notFunction", .undefined)
            nf("tmpl.notFunctionVar", .int(1))
            nf("tmpl.notFunctionStr", str)
            nf("tmpl.notFunctionObj", obj)
            nf("tmpl.notFunctionArr", arr)
            nf("tmpl.notFunctionNull", .null)
            nf("tmpl.notFunctionIdx", .undefined)
            // the nested call keeps only the failing inner call
            XCTAssertEqual(justJscSourceAppended(kind: .notAFunction, baseMessage: "", display: "undefined", span: "o.b(1)"), cap("tmpl.notFunctionNested").text)

            XCTAssertEqual(justJscSourceAppended(kind: .notAnObject, baseMessage: justJscNotAnObjectBase(h, .undefined), display: "", span: "undefined.x"),
                           cap("tmpl.notObjectUndef").text)
            XCTAssertEqual(justJscSourceAppended(kind: .notAnObject, baseMessage: justJscNotAnObjectBase(h, .null), display: "", span: "null[0]"),
                           cap("tmpl.notObjectNullIdx").text)
            XCTAssertEqual(justJscSourceAppended(kind: .notAnObject, baseMessage: justJscNotAnObjectBase(h, .null), display: "", span: "null.x = 1"),
                           cap("tmpl.notObjectSet").text)
            XCTAssertEqual(justJscSourceAppended(kind: .notAConstructor, baseMessage: justJscNotAConstructorBase(h, .undefined), display: "", span: "new u()"),
                           cap("tmpl.notConstructor").text)
            XCTAssertEqual(justJscSourceAppended(kind: .notAConstructor, baseMessage: justJscNotAConstructorBase(h, .int(1)), display: "", span: "new u(2)"),
                           cap("tmpl.notConstructorNum").text)
            // a callable is "function" (new Math.max(), new arrow)
            let fn = justNewObject(h, proto: nil, class: .nativeFunction); defer { justFree(h, .obj(fn)) }
            XCTAssertEqual(justJscValueDescription(h, .obj(fn)), "function")
            XCTAssertEqual(justJscSourceAppended(kind: .notAConstructor, baseMessage: justJscNotAConstructorBase(h, .obj(fn)), display: "", span: "new Math.max()"),
                           cap("tmpl.notConstructorFn").text)
            // the base forms without a source span: jsc's own spans-free texts
            _ = justThrowNotCallable(h, .undefined)
            XCTAssertEqual(justExceptionText(h), "TypeError: \(cap("rt.callUndefined").text)")
            _ = justThrowNotCallable(h, .null)
            XCTAssertEqual(justExceptionText(h), "TypeError: \(cap("rt.callNull").text)")
            _ = justThrowNotCallable(h, .int(1))
            XCTAssertEqual(justExceptionText(h), "TypeError: \(cap("rt.funcCallThis").text)")
        }
    }

    func testFunctionCallBase() {
        XCTAssertEqual(justJscFunctionCallBase("o.f(1, 2)"), "o.f")
        XCTAssertEqual(justJscFunctionCallBase("a.b(c(d), e)"), "a.b")
        XCTAssertEqual(justJscFunctionCallBase("f(/* ) */ 1)"), "f")
        XCTAssertNil(justJscFunctionCallBase("(x)"))
        XCTAssertNil(justJscFunctionCallBase("abc"))
    }

    func testValueDescriptions() {
        withHeap { h in
            XCTAssertEqual(justJscValueDescription(h, .int(5)), "5")
            XCTAssertEqual(justJscValueDescription(h, .bool(true)), "true")
            XCTAssertEqual(justJscValueDescription(h, .undefined), "undefined")
            let s = justNewString(h, "x"); defer { justFree(h, s) }
            XCTAssertEqual(justJscValueDescription(h, s), "\"x\"")
            let o = justNewObjectValue(h, proto: nil); defer { justFree(h, o) }
            XCTAssertEqual(justJscValueDescription(h, o), "Object")
            XCTAssertEqual(justJscDisplayValue(h, o), "an instance of Object")
        }
    }

    // MARK: RegExp: QuickJS-style compiler errors -> JSC

    func testRegExpErrorMappingAgainstJSC() {
        var checked = 0, jscErrors = 0
        var diverge: [String] = []
        for row in jscCapturedTexts where row.id.hasPrefix("re.") {
            let parts = row.src.components(separatedBy: "\u{1}")
            let pattern = parts[0], flags = parts.count > 1 ? parts[1] : ""
            guard let f = lreParseFlags(flags) else {
                // invalid flags: never reaches the compiler; the text is justRegExpInvalidFlagsText
                XCTAssertEqual(row.text, "\(justRegExpInvalidFlagsText)", row.id)
                checked += 1
                continue
            }
            let r = lreCompile(pattern: pattern, flags: f)
            checked += 1
            if row.name == "NOERR" {
                if let e = r.error, justRegExpJSCMessage(e, unicode: f.isUnicode) != nil { diverge.append("\(row.id): jsc accepts, compiler says \(e)") }
                continue
            }
            jscErrors += 1
            guard let e = r.error else { diverge.append("\(row.id): jsc \(row.text) but the compiler accepted /\(pattern)/\(flags)"); continue }
            let mapped = justRegExpJSCMessage(e, unicode: f.isUnicode)
            if mapped != row.text { diverge.append("\(row.id): /\(pattern)/\(flags) compiler \"\(e)\" -> \(mapped ?? "nil") vs jsc \(row.text)") }
        }
        XCTAssertGreaterThan(jscErrors, 60)
        // Differences that live in the COMPILER, not in the string mapping (one compiler string serves two JSC texts, or the
        // compiler accepts / words a pattern differently). RegExpCompiler.swift is MISC-02's; this list is the hand-off.
        let knownCompilerDivergences: Set<String> = [
            "re.nothingToRepeatCaret",        // /^*/ : the compiler accepts; JSC: SyntaxError nothing to repeat
            "re.nothingToRepeatLoneBraceU",   // /{/u : compiler "nothing to repeat"; JSC "incomplete {} quantifier" (but /{1}/u is "nothing to repeat")
            "re.lookbehindQuant",             // /(?<=a)*/ : compiler "nothing to repeat"; JSC "invalid quantifier"
            "re.vTripleAmp", "re.vMixedOps",  // /[a&&&b]/v and /[a&&b--c]/v : the compiler's two class-set strings are swapped vs JSC
        ]
        let ids = Set(diverge.map { String($0.prefix(while: { $0 != ":" })) })
        XCTAssertEqual(ids, knownCompilerDivergences, "RegExp error mapping diverges from jsc beyond the known list: \(diverge)")
        _ = checked
    }

    func testRegExpMappingNeverFallsThroughForKnownCompilerStrings() throws {
        // Every setError("...") of RegExpCompiler.swift must map to a JSC text (no "Invalid regular expression: <quickjs>").
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Just/RegExp/RegExpCompiler.swift")
        let src = try String(contentsOf: url, encoding: .utf8)
        let re = try NSRegularExpression(pattern: #"(?:setError\((?:[^"\n]*?\? )?|error: )"((?:[^"\\]|\\.)*)"(?: : "((?:[^"\\]|\\.)*)")?"#)
        var strings = Set<String>()
        for match in re.matches(in: src, range: NSRange(src.startIndex..., in: src)) {
            for index in 1..<match.numberOfRanges {
                if let range = Range(match.range(at: index), in: src) {
                    strings.insert(String(src[range]))
                }
            }
        }
        // Keep both direct diagnostic forms and both arms of the control-escape diagnostic in the inventory.
        for example in ["regular expression too large", "nothing to repeat", #"pattern ends after \\c"#, "invalid control escape"] {
            XCTAssertTrue(strings.contains(example), "failed to inventory \(example.debugDescription)")
        }
        for raw in strings {
            // Interpolations (\(name)) become a sample payload; unescape \\ and \'.
            var s = raw.replacingOccurrences(of: #"\(propName)"#, with: "Foo")
                .replacingOccurrences(of: #"\(name)"#, with: "a")
                .replacingOccurrences(of: #"\\\(num)"#, with: "\\2")
                .replacingOccurrences(of: "\\\\", with: "\\")
            s = s.replacingOccurrences(of: #"\(num)"#, with: "2")
            let m = justRegExpJSCMessage(s, unicode: true)
            if let m { XCTAssertTrue(m != "Invalid regular expression: " + s || ["regular expression too large", "nothing to repeat", "range out of order in character class"].contains(s), "unmapped compiler string \(s.debugDescription)") }
        }
    }

    // MARK: the capture script has not drifted from the installed jsc

    func testCaptureDoesNotDrift() throws {
        let jsc = "/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: jsc), "no system jsc")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [root.appendingPathComponent("Scripts/just_jsc_texts.sh").path, "check"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        try p.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "the installed jsc disagrees with JscCapturedTexts.swift: \(out.prefix(2000))")
    }
}
