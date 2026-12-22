// AtomTests — CORE-02: the generated JA block, the immortal atom table (all entry widths), index atoms, symbols,
// private names, the Symbol.for registry, custom element name bit, and the DOM / tokenizer / selector adapters.

import XCTest
@testable import Just

final class AtomTests: XCTestCase {
    private func withHeap(_ body: (JustHeapPtr) -> Void) {
        var o = JustOptions()
        justInstallRegisteredBuiltins = false      // registered families intern their own names (count test below)
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        justInstallRegisteredBuiltins = true
        body(h)
        justHeapDestroy(h)
    }
    private func latin1(_ h: JustHeapPtr, _ s: String) -> JustAtom { Array(s.utf8).withUnsafeBufferPointer { justAtomFromLatin1(h, $0) } }
    private func utf8(_ h: JustHeapPtr, _ s: String) -> JustAtom { Array(s.utf8).withUnsafeBufferPointer { justAtomFromUTF8(h, $0) } }
    private func utf16(_ h: JustHeapPtr, _ s: String) -> JustAtom { Array(s.utf16).withUnsafeBufferPointer { justAtomFromUTF16(h, $0) } }

    func testGeneratedBlockMatchesIds() {
        withHeap { h in
            XCTAssertEqual(JA.null, 0)
            XCTAssertGreaterThanOrEqual(justAtomCount(h), justPredefinedAtomCount)   // + names the registered builtin families intern at realm init
            // JeffJS ids are kept
            XCTAssertEqual(JA.null_, 1); XCTAssertEqual(JA.length, 48); XCTAssertEqual(JA.prototype, 61)
            XCTAssertEqual(JA.constructor, 62); XCTAssertEqual(JA.undefined, 71); XCTAssertEqual(JA.Math, 429)
            for (a, s) in [(JA.null_, "null"), (JA.length, "length"), (JA.constructor, "constructor"), (JA.NaN, "NaN"),
                           (JA.Infinity, "Infinity"), (JA.__mark, "__mark"), (JA.tag_div, "div"), (JA.attr_href, "href"),
                           (JA.emptyString, ""), (JA.if_, "if"), (JA.default_, "default")] {
                XCTAssertEqual(justAtom(h, s), a, s)
                XCTAssertEqual(justAtomToSwiftString(h, a), s)
                XCTAssertEqual(justAtomKind(h, a), .string)
            }
            XCTAssertEqual(JA.attr_data, JA.data)
            // every string atom of the blob interns back to its own id (so no duplicate, no wrong id)
            let t = justAtomTable(h)
            var n = 0
            for id in 1..<UInt32(justPredefinedAtomCount) {
                guard let e = t.entry(id), e.pointee.kind == 0, let name = t.name(id) else { continue }
                XCTAssertEqual(t.atom(name), id, name); n += 1
            }
            XCTAssertGreaterThan(n, 600)
        }
    }

    func testWidthsAgree() {
        withHeap { h in
            let a = [0x68, 0xE9, 0x6C, 0x6C, 0x6F].map { UInt8($0) }.withUnsafeBufferPointer { justAtomFromLatin1(h, $0) }
            XCTAssertEqual(utf16(h, "héllo"), a)
            XCTAssertEqual(utf8(h, "héllo"), a)               // U+00E9 is two UTF-8 bytes
            XCTAssertEqual(justAtom(h, "héllo"), a)
            XCTAssertEqual(justAtomToSwiftString(h, a), "héllo")
            let w = utf16(h, "日本語😀")
            XCTAssertEqual(utf8(h, "日本語😀"), w)
            XCTAssertNotEqual(w, a)
            XCTAssertEqual(justAtomToSwiftString(h, w), "日本語😀")
            XCTAssertEqual(utf16(h, "length"), JA.length)
            XCTAssertEqual(utf8(h, "length"), JA.length)
            // lone surrogate: WTF-8 and UTF-16 name the same atom; invalid UTF-8 becomes U+FFFD
            let lone = Array<UInt16>([0x61, 0xD800]).withUnsafeBufferPointer { justAtomFromUTF16(h, $0) }
            XCTAssertEqual([0x61, 0xED, 0xA0, 0x80].withUnsafeBufferPointer { justAtomFromUTF8(h, $0) }, lone)
            XCTAssertEqual([0x61, 0xFF].withUnsafeBufferPointer { justAtomFromUTF8(h, $0) }, utf16(h, "a\u{FFFD}"))
            XCTAssertEqual([0x61, 0xE2, 0x82].withUnsafeBufferPointer { justAtomFromUTF8(h, $0) }, utf16(h, "a\u{FFFD}\u{FFFD}"))
            // empty
            XCTAssertEqual(justAtomFromLatin1(h, UnsafeBufferPointer(start: nil, count: 0)), JA.emptyString)
            XCTAssertEqual(justAtomFromUTF16(h, UnsafeBufferPointer(start: nil, count: 0)), JA.emptyString)
        }
    }

    func testIndexAtoms() {
        withHeap { h in
            for s in ["0", "7", "42", "2147483646"] {
                for a in [latin1(h, s), utf16(h, s), utf8(h, s), justAtom(h, s)] {
                    XCTAssertTrue(justAtomIsIndex(a), s)
                    XCTAssertEqual(justAtomToSwiftString(h, a), s)
                    XCTAssertEqual(justAtomKind(h, a), .index)
                }
            }
            XCTAssertEqual(justAtomIndex(utf8(h, "2147483646")), 2147483646)
            for s in ["2147483647", "4294967296", "00", "01", "-1", "1.5", "1e3", " 1", "12345678901"] {
                let a = utf8(h, s)
                XCTAssertFalse(justAtomIsIndex(a), s)
                XCTAssertEqual(justAtomToSwiftString(h, a), s)
            }
            XCTAssertEqual(justIndexAtom(h, 0x7FFF_FFFF), utf8(h, "2147483647"))
            XCTAssertEqual(justIndexAtom(h, 5), justAtomIntTag | 5)
            let v = justAtomToValue(h, justAtomIntTag | 12)
            XCTAssertEqual(justStringCellToSwift(v.strPtr), "12"); justFree(h, v)
        }
    }

    func testStringCellsAndPropertyKeys() {
        withHeap { h in
            let s = justNewString(h, "someKey")
            let a = justToPropertyKey(h, s)
            XCTAssertEqual(s.strPtr.pointee.atom, a)                 // cached in the cell
            XCTAssertEqual(justAtom(h, "someKey"), a)
            XCTAssertEqual(justToPropertyKey(h, s), a)
            justFree(h, s)
            let w = justNewString(h, "日本")
            XCTAssertEqual(justToPropertyKey(h, w), utf16(h, "日本")); justFree(h, w)
            // the atom's value: an immortal shared cell
            let v1 = justAtomToValue(h, a), v2 = justAtomToValue(h, a)
            XCTAssertEqual(v1.bits, v2.bits)
            XCTAssertEqual(justStringCellToSwift(v1.strPtr), "someKey")
            justFree(h, v1); justFree(h, v2)
            let v3 = justAtomToValue(h, a); XCTAssertEqual(justStringCellToSwift(v3.strPtr), "someKey"); justFree(h, v3)
            XCTAssertEqual(justToPropertyKey(h, .int(5)), justAtomIntTag | 5)
            XCTAssertEqual(justToPropertyKey(h, .int(-3)), utf8(h, "-3"))
            XCTAssertEqual(justToPropertyKey(h, .double(7)), justAtomIntTag | 7)
            XCTAssertEqual(justToPropertyKey(h, .double(-0.0)), justAtomIntTag | 0)
            XCTAssertEqual(justToPropertyKey(h, .double(1.5)), utf8(h, "1.5"))
            XCTAssertEqual(justToPropertyKey(h, .double(4294967296)), utf8(h, "4294967296"))
            XCTAssertEqual(justToPropertyKey(h, .null), JA.null_)
            XCTAssertEqual(justToPropertyKey(h, .undefined), JA.undefined)
            XCTAssertEqual(justToPropertyKey(h, .trueValue), JA.true_)
        }
    }

    func testManyAtomsGrowTheTable() {
        withHeap { h in
            var ids: [JustAtom] = []
            for i in 0..<60_000 { ids.append(justAtom(h, "name_\(i)_x")) }
            XCTAssertEqual(Set(ids).count, 60_000)
            for i in stride(from: 0, to: 60_000, by: 997) {
                XCTAssertEqual(justAtom(h, "name_\(i)_x"), ids[i])
                XCTAssertEqual(justAtomToSwiftString(h, ids[i]), "name_\(i)_x")
            }
            XCTAssertEqual(justAtom(h, "length"), JA.length)
        }
    }

    func testSymbolsAndPrivateNames() {
        withHeap { h in
            let d = justNewString(h, "desc")
            justDup(d); justDup(d)
            let s1 = justNewSymbol(h, description: d)
            let s2 = justNewSymbol(h, description: d)
            XCTAssertTrue(s1.isSymbol)
            let a1 = s1.symPtr.pointee.atom, a2 = s2.symPtr.pointee.atom
            XCTAssertNotEqual(a1, a2)                                  // same description, distinct identity
            XCTAssertNotEqual(a1, justAtom(h, "desc"))
            XCTAssertEqual(justAtomKind(h, a1), .symbol)
            XCTAssertEqual(justToPropertyKey(h, s1), a1)
            let back = justAtomToValue(h, a1)
            XCTAssertEqual(back.bits, s1.bits); XCTAssertEqual(s1.symPtr.pointee.rc, 2)
            justFree(h, back)
            XCTAssertEqual(justAtomToSwiftString(h, a1), "desc")
            // private names
            let p = justNewSymbol(h, description: justNewString(h, "#x"), kind: 1)
            XCTAssertEqual(justAtomKind(h, p.symPtr.pointee.atom), .privateName)
            // freeing recycles the atom id
            justFree(h, s1)
            let s3 = justNewSymbol(h, description: .undefined)
            XCTAssertEqual(s3.symPtr.pointee.atom, a1)
            XCTAssertEqual(justAtomToSwiftString(h, a1), "")
            justFree(h, s3); justFree(h, s2); justFree(h, p)
            // a symbol that was a key is kept by the shape's reference (justSymbolKeep) and not freed with the last holder
            let k = justNewSymbol(h, description: .undefined)
            let ka = k.symPtr.pointee.atom
            justSymbolKeep(h, ka); justSymbolKeep(h, ka)
            XCTAssertEqual(k.symPtr.pointee.rc, 2)
            justFree(h, k)
            XCTAssertEqual(justAtomKind(h, ka), .symbol)
            let again = justAtomToValue(h, ka); XCTAssertTrue(again.isSymbol); justFree(h, again)
            justFree(h, d)
        }
    }

    func testWellKnownSymbols() {
        withHeap { h in
            XCTAssertEqual(justAtomKind(h, JA.symIterator), .symbol)
            XCTAssertNotEqual(justAtom(h, "Symbol.iterator"), JA.symIterator)   // the string is not the symbol
            let v = justWellKnownSymbol(h, JA.symIterator)
            XCTAssertTrue(v.isSymbol)
            XCTAssertEqual(v.symPtr.pointee.atom, JA.symIterator)
            XCTAssertEqual(justStringCellToSwift(v.symPtr.pointee.description.strPtr), "Symbol.iterator")
            XCTAssertEqual(justWellKnownSymbol(h, JA.symIterator).bits, v.bits)
            XCTAssertEqual(justToPropertyKey(h, v), JA.symIterator)
            justFree(h, v)
            for a in [JA.symToPrimitive, JA.symHasInstance, JA.symAsyncIterator, JA.symDispose, JA.symAsyncDispose] {
                XCTAssertEqual(justAtomKind(h, a), .symbol)
            }
        }
    }

    func testSymbolForRegistry() {
        withHeap { h in
            let k = justNewString(h, "reg")
            let s1 = justSymbolFor(h, k), s2 = justSymbolFor(h, k)
            XCTAssertEqual(s1.bits, s2.bits)
            let kk = justSymbolKeyFor(h, s1)
            XCTAssertEqual(justStringCellToSwift(kk.strPtr), "reg"); justFree(h, kk)
            let plain = justNewSymbol(h, description: justNewString(h, "reg"))
            XCTAssertTrue(justSymbolKeyFor(h, plain).isUndefined)
            XCTAssertNotEqual(plain.symPtr.pointee.atom, s1.symPtr.pointee.atom)
            // the registered symbol outlives every holder; the same string key still finds it
            justFree(h, s1); justFree(h, s2)
            let s3 = justSymbolFor(h, k); XCTAssertEqual(s3.symPtr.pointee.atom, s1.symPtr.pointee.atom); justFree(h, s3)
            // index-looking and wide keys
            let n = justNewString(h, "5"), w = justNewString(h, "日本")
            let sn = justSymbolFor(h, n), sw = justSymbolFor(h, w)
            XCTAssertEqual(justSymbolFor(h, n).bits, sn.bits); XCTAssertEqual(justSymbolFor(h, w).bits, sw.bits)
            XCTAssertNotEqual(sn.bits, sw.bits)
            justFree(h, n); justFree(h, w); justFree(h, k); justFree(h, plain)
        }
    }

    func testCustomElementNames() {
        withHeap { h in
            for s in ["my-element", "x-foo", "a-b", "a-", "my-élément", "a.b-c", "x-日本", "x-😀", "emotion-😍"] {
                XCTAssertTrue(justAtomIsValidCustomElementName(h, utf8(h, s)), s)
            }
            for s in ["div", "myelement", "-a", "My-element", "my-Element", "1-a", "a", "", "annotation-xml", "color-profile",
                      "font-face", "font-face-src", "font-face-uri", "font-face-format", "font-face-name", "missing-glyph", "x y-z", "x-\u{00D7}"] {
                XCTAssertFalse(justAtomIsValidCustomElementName(h, utf8(h, s)), s)
            }
            XCTAssertFalse(justAtomIsValidCustomElementName(h, justAtomIntTag | 3))
            XCTAssertFalse(justAtomIsValidCustomElementName(h, JA.symIterator))
            XCTAssertTrue(justAtomIsValidCustomElementName(h, utf16(h, "my-element")))   // same atom whatever the width
        }
    }

    func testAdaptersInternIntoTheEngineTable() {
        withHeap { h in
            let dom = JustEngineDOMAtomSink(heap: h)
            let d = Array("div".utf8).withUnsafeBufferPointer { dom.atom(latin1: $0) }
            XCTAssertEqual(d, JA.tag_div)
            XCTAssertEqual(dom.atom("class"), JA.attr_class)
            XCTAssertEqual(Array("Ünï".utf16).withUnsafeBufferPointer { dom.atom(utf16: $0) }, utf8(h, "Ünï"))
            XCTAssertEqual(Array([0xC3, 0x9C, 0x6E, 0xC3, 0xAF] as [UInt8]).withUnsafeBufferPointer { dom.atom(latin1: $0) }, utf8(h, "Ã\u{9C}nÃ¯"))
            XCTAssertEqual(dom.atom("data-x"), justAtom(h, "data-x"))
            XCTAssertEqual(dom.name(of: JA.tag_div), "div")
            XCTAssertNil(dom.name(of: 0))
            XCTAssertNotEqual(dom.atom(""), 0)
            XCTAssertEqual(dom.name(of: dom.atom("5")), "5")              // index-looking attribute name: tagged, non-zero

            var html = JustEngineHTMLAtomSink(heap: h)
            let tag = Array("span".utf8)
            XCTAssertEqual(tag.withUnsafeBufferPointer { html.atom($0.baseAddress!, $0.count) }, JA.tag_span)
            let wide = Array("x-日".utf8)
            XCTAssertEqual(wide.withUnsafeBufferPointer { html.atom($0.baseAddress!, $0.count) }, utf16(h, "x-日"))

            var sel = JustEngineSelectorAtomSink(heap: h)
            XCTAssertEqual(Array("href".utf16).withUnsafeBufferPointer { sel.atom($0) }, JA.attr_href)
            // the selector parser interns through it
            var s2 = JustEngineSelectorAtomSink(heap: h)
            let prog = JustSelectorCache(capacity: 16).program(for: "div.foo > a[href]", atoms: &s2)
            _ = prog
            XCTAssertEqual(justAtom(h, "foo"), Array("foo".utf16).withUnsafeBufferPointer { sel.atom($0) })

            // the arena runs on the engine table
            let arena = JustArena.create(sink: JustEngineDOMAtomSink(heap: h))
            XCTAssertEqual(arena.atom("id"), JA.attr_id); XCTAssertEqual(arena.atom("class"), JA.attr_class)
            _ = arena.destroy()
        }
    }

    func testSinkStruct() {
        withHeap { h in
            let s = JustAtomSink(heap: h)
            XCTAssertEqual(Array("prototype".utf8).withUnsafeBufferPointer { s.intern($0) }, JA.prototype)
            XCTAssertEqual(Array("prototype".utf16).withUnsafeBufferPointer { s.intern(units16: $0) }, JA.prototype)
            XCTAssertEqual(Array("prototype".utf8).withUnsafeBufferPointer { s.intern(latin1: $0) }, JA.prototype)
        }
    }
}
