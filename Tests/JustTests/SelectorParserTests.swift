// SelectorParserTests: the parsing half of JeffJS SelectorTests (testIsSupported,
// testSpecificity, pseudo-element parsing, escapes, combinators, attribute forms)
// against the compiled selector form (DOM-03). Matching tests belong to DOM-04.

import XCTest
@testable import Just

final class SelectorParserTests: XCTestCase {
    private var atoms = JustSelectorLocalAtoms()

    private func parse(_ s: String) -> JustSelectorProgram { JustSelectorParser<JustSelectorLocalAtoms>.parse(s, atoms: &atoms) }
    private func dump(_ s: String) -> String { let p = parse(s); return p.dump(name: atoms.name) }
    private func supported(_ s: String) -> Bool { parse(s).isSupported }
    private func spec(_ s: String) -> [Int] {
        guard let m = parse(s).maxSpecificity else { return [-1, -1, -1] }
        return [m.ids, m.classes, m.elements]
    }

    func testIsSupported() {
        for s in ["div", "*", ".a.b", "#id", "a:hover", "input:checked", "li:nth-child(2n+1)",
                  "li:nth-child(2n of .x)", "p:is(.a, .b)", "p:where(.a)", "p:not(.a, .b)",
                  "section:has(> .x)", ":root", ":scope > a", "[href$='.pdf' i]", "::before",
                  "::marker", "::placeholder", ":visited", ":lang(en)", ":dir(rtl)", ":defined",
                  "a ~ b + c > d e",
                  // JeffJS's own test lists these as unsupported, but its parser implements them
                  // (CSS Scoping added after the test); the code is the reference.
                  ":host", "::slotted(a)", "::part(foo)", ":host(.x)", ":host-context(.y)"] {
            XCTAssertTrue(supported(s), "expected supported: \(s)")
        }
        for s in [":blink", "div >", "", "   ", "p::-webkit-scrollbar", "svg|rect", ":has()", "div..a",
                  "a,", ",a", "a,,b", "> a", "+ a", "a > > b", "::slotted(a b)", "p:not()", ":lang()"] {
            XCTAssertFalse(supported(s), "expected unsupported/invalid: \(s)")
        }
    }

    func testSpecificity() {
        XCTAssertEqual(spec("*"), [0, 0, 0])
        XCTAssertEqual(spec("div"), [0, 0, 1])
        XCTAssertEqual(spec("ul li"), [0, 0, 2])
        XCTAssertEqual(spec(".cls"), [0, 1, 0])
        XCTAssertEqual(spec("#id"), [1, 0, 0])
        XCTAssertEqual(spec("[type='text']"), [0, 1, 0])
        XCTAssertEqual(spec("a:hover"), [0, 1, 1])
        XCTAssertEqual(spec("li:nth-child(2)"), [0, 1, 1])
        XCTAssertEqual(spec(":is(.a, #b)"), [1, 0, 0])
        XCTAssertEqual(spec(":not(.a, div)"), [0, 1, 0])
        XCTAssertEqual(spec("p:is(.a, div em)"), [0, 1, 1])
        XCTAssertEqual(spec(":where(#b, .a)"), [0, 0, 0])
        XCTAssertEqual(spec("p:where(#b)"), [0, 0, 1])
        XCTAssertEqual(spec("div:has(#x)"), [1, 0, 1])
        XCTAssertEqual(spec("div:has(> .x)"), [0, 1, 1])
        XCTAssertEqual(spec("li:nth-child(2n of .hit)"), [0, 2, 1])
        XCTAssertEqual(spec("li:nth-last-child(1 of #x)"), [1, 1, 1])
        XCTAssertEqual(spec("::before"), [0, 0, 1])
        XCTAssertEqual(spec("p::before"), [0, 0, 2])
        XCTAssertEqual(spec("p.lead::first-line"), [0, 1, 2])
        XCTAssertEqual(spec("div, #a"), [1, 0, 0])
        XCTAssertEqual(spec(":host"), [0, 1, 0])
        XCTAssertEqual(spec(":host(#a)"), [1, 1, 0])
        XCTAssertEqual(spec("::slotted(.a)"), [0, 1, 1])
        XCTAssertTrue(parse("#a").maxSpecificity! > parse(".a.b.c").maxSpecificity!)
        XCTAssertTrue(parse(".a").maxSpecificity! > parse("div span").maxSpecificity!)
        XCTAssertNil(parse("").maxSpecificity)
    }

    func testPseudoElementsParse() {
        let cases: [(String, JustPseudoElement)] = [
            ("p::before", .before), ("p::after", .after), ("li::marker", .marker),
            ("input::placeholder", .placeholder), ("p::selection", .selection),
            ("p::first-line", .firstLine), ("p::first-letter", .firstLetter),
            ("p:before", .before), ("p:after", .after), ("p:first-line", .firstLine), ("p:first-letter", .firstLetter),
            ("::backdrop", .backdrop), ("input::file-selector-button", .fileSelectorButton),
            ("::slotted(a)", .slotted), ("::part(foo bar)", .part),
        ]
        for (s, expected) in cases {
            let p = parse(s)
            XCTAssertEqual(p.count, 1, s)
            XCTAssertEqual(JustSelectorProgram.pseudoElement(p.selector(0)), expected, s)
            XCTAssertTrue(p.isSupported, s)
            withExtendedLifetime(p) {}
        }
        let plain = parse("p")
        withExtendedLifetime(plain) { XCTAssertNil(JustSelectorProgram.pseudoElement(plain.selector(0))) }
        XCTAssertEqual(dump("p::before"), "p::before")
    }

    func testEscapesAndTagCasing() {
        XCTAssertEqual(dump(".hover\\:bg-blue"), ".hover:bg-blue")
        XCTAssertEqual(dump(".w-1\\/2"), ".w-1/2")
        XCTAssertEqual(dump("#\\31 0"), "#10")             // hex escape + one terminating space
        XCTAssertEqual(dump("#\\31 0 > p"), "#10 > p")
        XCTAssertEqual(dump("DIV"), dump("div"))            // tag names intern lowercased
        XCTAssertEqual(dump("DIV.Foo"), "div.Foo")          // class names keep case
        XCTAssertEqual(dump("|div"), "div")
        XCTAssertEqual(dump("*|div"), "div")
        XCTAssertEqual(dump("*|*"), "*")
        XCTAssertEqual(dump(".\\1F600"), ".\u{1F600}")
        XCTAssertEqual(dump(".a\\0 b"), ".a\u{FFFD}b")
        XCTAssertEqual(dump(".\u{E9}t\u{E9}"), ".\u{E9}t\u{E9}")
    }

    func testAtomsShared() {
        let p = parse("div.a > p.a")
        XCTAssertEqual(p.count, 1)
        // `.a` twice interns to one atom; subject-first layout.
        let c0 = JustSelectorProgram.firstCompound(p.selector(0))
        let c1 = JustSelectorProgram.nextCompound(c0)
        XCTAssertEqual(c0[1] & 0xFF, JSelCombinator.child)
        XCTAssertEqual(c1[1] & 0xFF, JSelCombinator.none)
        XCTAssertEqual(atoms.name(c0[3 + Int(c0[1] >> 16) + 1]), "p")
        XCTAssertEqual(c0[1] >> 16, 2)    // two ancestor keys on the subject: tag p, class a
    }

    func testCombinators() {
        XCTAssertEqual(dump("#s > p"), "#s > p")
        XCTAssertEqual(dump("#s>p"), "#s > p")
        XCTAssertEqual(dump("#s   >   p"), "#s > p")
        XCTAssertEqual(dump("#p1 + p"), "#p1 + p")
        XCTAssertEqual(dump("#p1+p"), "#p1 + p")
        XCTAssertEqual(dump("#p1 ~ p"), "#p1 ~ p")
        XCTAssertEqual(dump("#p1~*"), "#p1 ~ *")
        XCTAssertEqual(dump("#root div p"), "#root div p")
        XCTAssertEqual(dump("#p1, span, article p"), "#p1, span, article p")
        XCTAssertEqual(dump("a ~ b + c > d e"), "a ~ b + c > d e")
        XCTAssertEqual(dump("  a \t\n b  "), "a b")
        XCTAssertFalse(parse("div >").isValid)
        XCTAssertFalse(parse("div > > p").isValid)
        XCTAssertFalse(parse("> p").isValid)       // leading combinator: :has() only
        XCTAssertEqual(parse("a, > b").count, 1)   // the valid group survives; the list is invalid
        XCTAssertFalse(parse("a, > b").isValid)
    }

    func testPureDescendantPrefixFlag() {
        // pure = every combinator left of the compound is descendant.
        func flags(_ s: String) -> [Bool] {
            let p = parse(s); var out: [Bool] = []
            var c = JustSelectorProgram.firstCompound(p.selector(0))
            for _ in 0..<JustSelectorProgram.compoundCount(p.selector(0)) { out.append(c[1] & 0x100 != 0); c = JustSelectorProgram.nextCompound(c) }
            return out   // subject first
        }
        XCTAssertEqual(flags("a b c"), [true, true, true])
        XCTAssertEqual(flags("a > b c"), [false, true, true])      // c: combinator b>... left of b is '>' -> not pure
        XCTAssertEqual(flags("a b > c"), [true, true, true])
    }

    func testAttributeSelectors() {
        XCTAssertEqual(dump("[title]"), "[title]")
        XCTAssertEqual(dump("[data-role='primary']"), "[data-role=\"primary\"]")
        XCTAssertEqual(dump("[data-role~='Nav']"), "[data-role~=\"Nav\"]")
        XCTAssertEqual(dump("[lang|='en']"), "[lang|=\"en\"]")
        XCTAssertEqual(dump("[href^='https']"), "[href^=\"https\"]")
        XCTAssertEqual(dump("[href$='.pdf' i]"), "[href$=\".pdf\" i]")
        XCTAssertEqual(dump("[href*=example s]"), "[href*=\"example\" s]")
        XCTAssertEqual(dump("[HREF=a]"), "[href=\"a\"]")            // names lowercased
        XCTAssertEqual(dump("[ type = \"text\" ]"), "[type=\"text\"]")
        XCTAssertEqual(dump("[x='a\\'b']"), "[x=\"a'b\"]")
        XCTAssertEqual(dump("[|x]"), "[x]")
        XCTAssertEqual(dump("[*|x]"), "[x]")
        for bad in ["[", "[x", "[=a]", "[x=]", "[x!=a]", "[x=a q]", "[x=a i"] {
            XCTAssertFalse(parse(bad).isValid, bad)
        }
        // `=` carries the interned value atom; others do not.
        let eq = parse("[a=b]"); var c = JustSelectorProgram.firstCompound(eq.selector(0))
        let op = c + 3 + Int(c[1] >> 16)
        XCTAssertEqual(JSelOp.kind(op[0]), JSelOp.attribute)
        XCTAssertEqual(atoms.name(op[2]), "b")
        _ = c; c = JustSelectorProgram.nextCompound(c)
    }

    func testStructuralAndNth() {
        XCTAssertEqual(dump("li:nth-child(odd)"), "li:nth-child(2,1)")
        XCTAssertEqual(dump("li:nth-child(even)"), "li:nth-child(2,0)")
        XCTAssertEqual(dump("li:nth-child(2n+1)"), "li:nth-child(2,1)")
        XCTAssertEqual(dump("li:nth-child(-n+3)"), "li:nth-child(-1,3)")
        XCTAssertEqual(dump("li:nth-child( 3 )"), "li:nth-child(0,3)")
        XCTAssertEqual(dump("li:nth-child(n)"), "li:nth-child(1,0)")
        XCTAssertEqual(dump("li:nth-last-child(2n - 1)"), "li:nth-last-child(2,-1)")
        XCTAssertEqual(dump("p:nth-of-type(3n)"), "p:nth-of-type(3,0)")
        XCTAssertEqual(dump("p:nth-last-of-type(+n+2)"), "p:nth-last-of-type(1,2)")
        XCTAssertEqual(dump("li:nth-child(2n of .hit, #x)"), "li:nth-child(2,0 of .hit, #x)")
        XCTAssertEqual(dump("li:nth-child(2n OF .hit)"), "li:nth-child(2,0 of .hit)")
        XCTAssertFalse(parse("li:nth-child(2n of ,)").isValid)
        for bad in ["li:nth-child(foo)", "li:nth-child()", "li:nth-child(2n+)", "li:nth-child(2n 1)", "li:nth-of-type(x)", "li:nth-child(1.5)"] {
            XCTAssertFalse(parse(bad).isValid, bad)
        }
    }

    func testLogicalAndHas() {
        XCTAssertEqual(dump("p:not(.a, .b)"), "p:not(.a, .b)")
        XCTAssertEqual(dump("p:is(.a, div em)"), "p:is(.a, div em)")
        XCTAssertEqual(dump("p:matches(.a)"), "p:is(.a)")
        XCTAssertEqual(dump("p:-webkit-any(.a)"), "p:is(.a)")
        XCTAssertEqual(dump("p:where(.a)"), "p:where(.a)")
        // :is is forgiving, :not is not
        XCTAssertEqual(dump(":is(.a, , .b)"), ":is(.a, .b)")
        XCTAssertTrue(parse(":is(.a,,.b)").isValid)
        XCTAssertFalse(parse(":not(.a,,.b)").isValid)
        XCTAssertEqual(dump("p:is(>)"), "p<never>")
        // :has holds ANCHORED selectors (leading :scope) so the plain matcher can run them
        XCTAssertEqual(dump("section:has(> .x, + .y, z)"), "section:has(:scope > .x, :scope + .y, :scope z)")
    }

    func testPseudoClassesAndLangDir() {
        for (s, op) in [(":root", JSelOp.root), (":first-child", JSelOp.firstChild), (":hover", JSelOp.hover),
                        (":focus-visible", JSelOp.focusVisible), (":checked", JSelOp.checked), (":defined", JSelOp.defined),
                        (":read-only", JSelOp.readOnly), (":visited", JSelOp.neverMatches), (":local-link", JSelOp.neverMatches)] {
            let prog = parse(s)
            let c = JustSelectorProgram.firstCompound(prog.selector(0))
            let o = c + 3 + Int(c[1] >> 16)
            XCTAssertEqual(JSelOp.kind(o[0]), op, s)
            XCTAssertTrue(prog.isSupported, s)
        }
        XCTAssertEqual(dump(":lang(en, FR-ca, \"de\")"), ":lang(en,fr-ca,de)")
        XCTAssertEqual(dump(":dir(RTL)"), ":dir(rtl)")
        XCTAssertEqual(dump(":dir(sideways)"), "<never>")
        XCTAssertTrue(parse(":dir(sideways)").isSupported)
        // :lang key: shared primary subtag becomes an ancestor Bloom key; `*` and mixed do not.
        var keep: [JustSelectorProgram] = []
        func keyCount(_ s: String) -> Int { let p = parse(s); keep.append(p); return Int(JustSelectorProgram.firstCompound(p.selector(0))[1] >> 16) }
        XCTAssertEqual(keyCount(":lang(en, en-US)"), 1)
        XCTAssertEqual(keyCount(":lang(en, fr)"), 0)
        XCTAssertEqual(keyCount(":lang(*-US)"), 0)
        // :is keys: only what every alternative requires
        XCTAssertEqual(keyCount("p:is(.a.x, .a.y)"), 2)       // tag p + common class a
        XCTAssertEqual(keyCount("p:is(.a, .b)"), 1)
    }

    func testShadowSelectors() {
        XCTAssertEqual(dump(":host"), ":host")
        XCTAssertEqual(dump(":host(.h)"), ":host(.h)")
        XCTAssertEqual(dump(":host-context(.outer)"), ":host-context(.outer)")
        XCTAssertEqual(dump(":host > .wrap"), ":host > .wrap")
        XCTAssertEqual(dump("::part(a b)"), "::part(a b)::part")
        XCTAssertFalse(parse(":host(a b)").isValid)
        XCTAssertFalse(parse("::slotted(a b)").isValid)
        XCTAssertFalse(parse("::part()").isValid)
    }

    func testRecoveryAndGarbage() {
        for bad in ["div..a", "#", ".", "a#", ":", "::", "a!b", "(", ")", "a)", "[a", "a b >", "a{}"] {
            let p = parse(bad)
            XCTAssertFalse(p.isValid, bad)
        }
        XCTAssertEqual(parse("a, b!").count, 1)
        // never hangs, never crashes, on random-ish input
        for s in ["\\", "a\\", "[a='", ":not(", ":is(((", "a:nth-child(", "\"", "a:lang(\"x", String(repeating: "(", count: 200)] { _ = parse(s) }
    }

    func testUTF16AndLatin1Entry() {
        let s = "p.\u{1F600}x"
        var a = JustSelectorLocalAtoms()
        let p16 = Array(s.utf16).withUnsafeBufferPointer { JustSelectorParser<JustSelectorLocalAtoms>.parse($0, atoms: &a) }
        XCTAssertEqual(p16.dump(name: a.name), "p.\u{1F600}x")
        let p8 = Array("div.b".utf8).withUnsafeBufferPointer { JustSelectorParser<JustSelectorLocalAtoms>.parse(latin1: $0, atoms: &a) }
        XCTAssertEqual(p8.dump(name: a.name), "div.b")
    }

    func testCache() {
        let cache = JustSelectorCache(capacity: 8)
        var a = JustSelectorLocalAtoms()
        let p1 = cache.program(for: "div > p, .x", atoms: &a)
        let atomCount = a.names.count
        let p2 = cache.program(for: "div > p, .x", atoms: &a)
        XCTAssertTrue(p1 === p2)
        XCTAssertEqual(cache.hits, 1); XCTAssertEqual(cache.misses, 1)
        XCTAssertEqual(a.names.count, atomCount, "a hit interns nothing")
        for i in 0..<40 { _ = cache.program(for: ".c\(i)", atoms: &a) }
        XCTAssertLessThanOrEqual(cache.count, 8)
        let p3 = cache.program(for: "div > p, .x", atoms: &a)   // rebuilt after eviction, still correct
        XCTAssertEqual(p3.dump(name: a.name), "div > p, .x")
        // invalid lists are cached too (the cache never throws)
        XCTAssertFalse(cache.program(for: "div >", atoms: &a).isValid)
        XCTAssertTrue(cache.program(for: "div >", atoms: &a).isValid == false)
    }
}
