// InlineStyleTests (DOM-10): element.style over the parsed declaration block in the node's ext, synced with the
// `style` attribute. Ports InlineStyleHostConformance (writes go through the block and the attribute, other
// attribute writers invalidate the block, one parse per element, no-element/invalid inputs ignored).
// Divergences from the JeffJS test host, deliberate: setProperty of an existing name updates in place (CSSOM,
// WebKit) instead of moving it to the end; names are not trimmed; "invalid" is structural (unbalanced, top-level
// `;`/`!`), not the host's "bad" marker.

import XCTest
@testable import Just

final class InlineStyleTests: XCTestCase {
    private struct Env {
        let arena: JustArena
        let st: JustInlineStyleStore
        let doc: JustNodeRef
        let styleAtom: UInt32
        func div() -> JustNodeRef {
            let e = arena.createElement(tag: arena.atom("div"), ownerDocument: doc)
            arena.appendChild(doc, e); e.release(); return e
        }
        func setStyleAttr(_ e: JustNodeRef, _ v: String) { let s = arena.string(v); arena.setAttr(e, name: styleAtom, value: s); s.release() }
        func styleAttr(_ e: JustNodeRef) -> String? { e.attribute(styleAtom)?.toString() }
    }

    private func make(writer: JustAttrWriter? = nil, ctx: UnsafeMutableRawPointer? = nil) -> Env {
        let arena = JustArena.create(sink: JustSimpleAtomSink())
        arena.setWillFree(ctx: nil) { _, n in JustInlineStyleStore.destroy(n.assumingMemoryBound(to: JustNode.self)) }
        let st = JustInlineStyleStore(arena: arena, writer: writer, writerCtx: ctx)
        return Env(arena: arena, st: st, doc: arena.createDocument(), styleAtom: st.styleAtom)
    }

    func testWritesGoThroughTheBlockAndTheAttribute() {
        let t = make(); let e = t.div(); let s = t.st
        s.setProperty(e, "color", "red")
        s.setProperty(e, "margin-top", "4px", "important")
        s.setProperty(e, "color", "blue")
        XCTAssertEqual(t.styleAttr(e), "color: blue; margin-top: 4px !important;")
        XCTAssertEqual(s.cssText(e), "color: blue; margin-top: 4px !important;")
        XCTAssertEqual(s.propertyValue(e, "color"), "blue")
        XCTAssertEqual(s.propertyPriority(e, "margin-top"), "important")
        // invalid value, bad priority, removing an absent property: nothing written
        XCTAssertFalse(s.setProperty(e, "color", "rgb(1,2"))
        XCTAssertFalse(s.setProperty(e, "width", "1px", "nope"))
        XCTAssertFalse(s.setProperty(e, "width", "1px; height: 2px"))
        XCTAssertFalse(s.setProperty(e, "width", "1px !important"))
        XCTAssertEqual(s.removeProperty(e, "height"), "")
        XCTAssertEqual(t.styleAttr(e), "color: blue; margin-top: 4px !important;")
        XCTAssertEqual(s.removeProperty(e, "color"), "blue")
        XCTAssertEqual(t.styleAttr(e), "margin-top: 4px !important;")
        XCTAssertTrue(s.setProperty(e, "left", "2px"))
        XCTAssertEqual(t.styleAttr(e), "margin-top: 4px !important; left: 2px;")
        // empty value removes
        XCTAssertTrue(s.setProperty(e, "left", ""))
        XCTAssertEqual(t.styleAttr(e), "margin-top: 4px !important;")
        // case: names lowercase, !important priority is ASCII case-insensitive, custom properties keep case
        s.setProperty(e, "COLOR", "red", "IMPORTANT")
        s.setProperty(e, "--My-Var", " 1 ")
        XCTAssertEqual(t.styleAttr(e), "margin-top: 4px !important; color: red !important; --My-Var: 1;")
        XCTAssertEqual(s.propertyValue(e, "--my-var"), "")
        XCTAssertEqual(s.propertyValue(e, "--My-Var"), "1")
        XCTAssertEqual(s.length(e), 3)
        XCTAssertEqual(s.item(e, 1).map { $0.toString() }, "color")
        XCTAssertNil(s.item(e, 3))
    }

    func testOtherAttributeWritesInvalidateTheBlock() {
        let t = make(); let e = t.div(); let s = t.st
        s.setProperty(e, "color", "red")
        t.setStyleAttr(e, "width: 3px; height: rgb(1,")          // unterminated function: kept (auto-closed)
        XCTAssertEqual(s.propertyValue(e, "width"), "3px")
        XCTAssertEqual(s.propertyValue(e, "color"), "")
        XCTAssertEqual(s.cssText(e), "width: 3px; height: rgb(1,;")
        t.setStyleAttr(e, "width: 3px")
        s.setProperty(e, "top", "1px")
        XCTAssertEqual(t.styleAttr(e), "width: 3px; top: 1px;")
        t.arena.removeAttr(e, name: t.styleAtom)
        XCTAssertEqual(s.cssText(e), "")
        XCTAssertEqual(s.propertyValue(e, "top"), "")
        s.setCssText(e, "a: 1; b: ); c: 2")
        XCTAssertEqual(t.styleAttr(e), "a: 1; c: 2;")
        XCTAssertEqual(s.propertyValue(e, "c"), "2")
        s.setCssText(e, "")
        XCTAssertEqual(t.styleAttr(e), "")                       // an empty attribute, not absent
        // an element whose attribute came from the parser path
        let p = t.div(); t.setStyleAttr(p, "color: green")
        XCTAssertEqual(s.propertyValue(p, "color"), "green")
    }

    func testParseRules() {
        let t = make(); let e = t.div(); let s = t.st
        t.setStyleAttr(e, "  COLOR : Red ;; margin:0 auto!important;/*c*/ background: url(a;b) ; x: \"a;b\"; 1bad: 2; novalue; : 3; -x-y: z ")
        XCTAssertEqual(s.cssText(e), "color: Red; margin: 0 auto !important; background: url(a;b); x: \"a;b\"; -x-y: z;")
        XCTAssertEqual(s.propertyPriority(e, "margin"), "important")
        // duplicates: the last occurrence wins, at its position
        t.setStyleAttr(e, "a: 1; b: 2; a: 3")
        XCTAssertEqual(s.cssText(e), "b: 2; a: 3;")
        // !important spacing/case, double bang drops the declaration, empty custom property kept
        t.setStyleAttr(e, "a: 1 ! IMPORTANT; b: 2 !important !important; --c:;")
        XCTAssertEqual(s.cssText(e), "a: 1 !important; --c: ;")
        // comments inside values
        t.setStyleAttr(e, "margin: 1px/**/2px /* x */")
        XCTAssertEqual(s.propertyValue(e, "margin"), "1px 2px")
        // shorthands pass through untouched
        s.setProperty(e, "margin", "1px 2px 3px 4px"); s.setProperty(e, "margin-top", "9px")
        XCTAssertEqual(t.styleAttr(e), "margin: 1px 2px 3px 4px; margin-top: 9px;")
        // unicode
        s.setProperty(e, "content", "\"\u{00E9}\u{4E2D}\"")
        XCTAssertEqual(s.propertyValue(e, "content"), "\"\u{00E9}\u{4E2D}\"")
    }

    func testOneParsePerElementAcrossWrites() {
        let t = make(); let e = t.div(); let s = t.st
        t.setStyleAttr(e, "color: red")
        _ = s.propertyValue(e, "color")
        XCTAssertTrue(s.isInSync(e))
        for i in 0..<100 { s.setProperty(e, "p\(i % 10)", "\(i)px"); s.setProperty(e, "color", "blue"); _ = s.propertyValue(e, "color") }
        XCTAssertTrue(s.isInSync(e), "own writes keep the block valid (no re-parse)")
        // another writer makes it stale; the next read re-syncs
        t.setStyleAttr(e, "top: 1px")
        XCTAssertFalse(s.isInSync(e))
        XCTAssertEqual(s.length(e), 1)
        XCTAssertTrue(s.isInSync(e))
    }

    func testReadsDoNotAllocateABlockForUnstyledElements() {
        let t = make(); let e = t.div(); let s = t.st
        let before = JustInlineStyleStore.liveBlocks
        XCTAssertEqual(s.propertyValue(e, "color"), "")
        XCTAssertEqual(s.cssText(e), "")
        XCTAssertEqual(s.length(e), 0)
        XCTAssertNil(e.ext?.pointee.inlineStyle)
        XCTAssertEqual(JustInlineStyleStore.liveBlocks, before)
    }

    func testNonElementIgnored() {
        let t = make()
        let txt = t.arena.createText("x", ownerDocument: t.doc)
        XCTAssertFalse(t.st.setProperty(txt, "color", "red"))
        t.st.setCssText(txt, "color: red")
        XCTAssertEqual(t.st.cssText(txt), "")
        txt.release()
    }

    private static var writes: [String] = []
    func testHostWriterReceivesEveryWrite() {
        Self.writes = []
        let w: JustAttrWriter = { _, node, atom, str in
            let n = JustNodeRef(node.assumingMemoryBound(to: JustNode.self))
            let s = JustDOMStr(h: str.assumingMemoryBound(to: JustDOMStrHeader.self))
            InlineStyleTests.writes.append(s.toString())
            n.arena.setAttr(n, name: atom, value: s)      // the host's mutation machinery would run here
        }
        let t = make(writer: w); let e = t.div()
        t.st.setProperty(e, "color", "red"); t.st.setProperty(e, "width", "1px"); t.st.setProperty(e, "color", "")
        XCTAssertEqual(Self.writes, ["color: red;", "color: red; width: 1px;", "width: 1px;"])
        XCTAssertTrue(t.st.isInSync(e))
    }

    func testNoLeaksAfterDestroy() {
        let t = make()
        let live0 = JustInlineStyleStore.liveBlocks
        for _ in 0..<50 {
            let e = t.div()
            t.st.setProperty(e, "color", "red"); t.st.setProperty(e, "a-b", "1", "important")
            t.st.setCssText(e, "x: 1; y: 2; x: 3")
        }
        XCTAssertEqual(JustInlineStyleStore.liveBlocks, live0 + 50)
        t.doc.release()
        XCTAssertEqual(JustInlineStyleStore.liveBlocks, live0)
        XCTAssertEqual(t.arena.liveStrings, 0)
        XCTAssertEqual(t.arena.destroy(), 0)
    }
}
