// DOMArenaTests (DOM-00): node arena, tree primitives, attributes, id map, ownership.
// Ports DOMSiblingPositionTests (random tree surgery checked against a model) and adds alloc/free/leak stress.

import XCTest
@testable import Just

private struct RNG {
    var s: UInt64
    mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s >> 33 }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func chance(_ pct: Int) -> Bool { int(100) < pct }
    mutating func pick<T>(_ a: [T]) -> T { a[int(a.count)] }
}

final class DOMArenaTests: XCTestCase {
    private func makeArena() -> (JustArena, JustSimpleAtomSink) {
        let sink = JustSimpleAtomSink()
        return (JustArena.create(sink: sink), sink)
    }

    private func kids(_ n: JustNodeRef) -> [JustNodeRef] {
        var out: [JustNodeRef] = []
        var c = n.firstChild
        while let x = c { out.append(x); c = x.nextSibling }
        return out
    }

    // MARK: layout

    func testLayoutAndBytesPerNode() {
        XCTAssertEqual(MemoryLayout<JustNode>.size, 96)
        XCTAssertEqual(MemoryLayout<JustNode>.stride, 96)
        XCTAssertEqual(MemoryLayout<JustAttrs>.stride, 24)
        XCTAssertEqual(MemoryLayout<JustDOMAttr>.stride, 16)
        print("DOM-00 bytes: JustNode=\(MemoryLayout<JustNode>.stride) JustNodeExt=\(MemoryLayout<JustNodeExt>.stride) JustAttrs hdr=\(MemoryLayout<JustAttrs>.stride) JustDOMAttr=\(MemoryLayout<JustDOMAttr>.stride) JustDOMStr hdr=\(MemoryLayout<JustDOMStrHeader>.stride) slab nodes=\(JustArenaConst.nodesPerSlab)")
        let (a, _) = makeArena()
        let n = 100_000
        let doc = a.createDocument()
        let tag = a.atom("li")
        for _ in 0..<n { let e = a.createElement(tag: tag); a.appendChild(doc, e); e.release() }
        let slabBytes = a.slabCount * JustArenaConst.slabBytes
        print("DOM-00 bare element: \(Double(slabBytes) / Double(n)) bytes/node including slab slack (\(a.slabCount) slabs)")
        XCTAssertLessThan(Double(slabBytes) / Double(n), 97.0)
        doc.release()
        XCTAssertEqual(a.liveNodes, 0)
        XCTAssertEqual(a.destroy(), 0)
    }

    // MARK: ported DOMSiblingPositionTests

    private func verify(_ a: JustArena, _ model: [UInt32: [JustNodeRef]], _ pool: [JustNodeRef], _ label: String) {
        var parentOf: [UInt32: UInt32] = [:]
        for (p, cs) in model { for c in cs { parentOf[c.p.pointee.index] = p } }
        for (pi, cs) in model {
            let par = a.nodePtr(pi)
            let actual = kids(JustNodeRef(par))
            XCTAssertEqual(actual.map { $0.p }, cs.map { $0.p }, label)
            XCTAssertEqual(JustNodeRef(par).childCount, cs.count, label)
            // backward walk agrees
            var back: [JustNodePtr] = []
            var c = JustNodeRef(par).lastChild
            while let x = c { back.append(x.p); c = x.previousSibling }
            XCTAssertEqual(back.reversed().map { $0 }, cs.map { $0.p }, label)
        }
        for n in pool {
            guard let pi = parentOf[n.p.pointee.index] else {
                XCTAssertNil(n.parent, label); XCTAssertNil(n.siblingPosition(), label); continue
            }
            let cs = model[pi]!
            let i = cs.firstIndex { $0 == n }!
            var ei = 0, total = 0
            for (j, c) in cs.enumerated() where c.isElement { if j < i { ei += 1 }; total += 1 }
            let pos = n.siblingPosition()
            XCTAssertEqual(pos?.index, i, label)
            XCTAssertEqual(pos?.elementIndex, ei, label)
            XCTAssertEqual(pos?.elementCount, total, label)
            XCTAssertEqual(n.sibling(offset: 1), i + 1 < cs.count ? cs[i + 1] : nil, label)
            XCTAssertEqual(n.sibling(offset: -1), i > 0 ? cs[i - 1] : nil, label)
            XCTAssertEqual(n.nextElementSibling(), cs[(i + 1)...].first { $0.isElement }, label)
            XCTAssertEqual(n.previousElementSibling(), cs[..<i].last { $0.isElement }, label)
        }
    }

    func testPositionsSurviveRandomTreeSurgery() {
        var r = RNG(s: 0x51B1)
        for round in 0..<60 {
            let (a, _) = makeArena()
            let li = a.atom("li"), p = a.atom("p"), b = a.atom("b"), div = a.atom("div")
            let docs = [a.createDocument(), a.createDocument()]
            var pool: [JustNodeRef] = docs
            var containers: [JustNodeRef] = []
            var model: [UInt32: [JustNodeRef]] = [:]
            func parentIdx(_ n: JustNodeRef) -> UInt32? { n.parent?.p.pointee.index }
            func mdetach(_ n: JustNodeRef) {
                if let pi = parentIdx(n) { model[pi]!.removeAll { $0 == n } }
            }
            for d in docs {
                let root = a.createElement(tag: div)
                a.appendChild(d, root); model[d.p.pointee.index, default: []].append(root)
                containers.append(root); pool.append(root)
            }
            func fresh() -> JustNodeRef {
                let n = r.chance(25) ? a.createText("t") : a.createElement(tag: r.pick([li, p, b]))
                pool.append(n)
                if n.isElement, r.chance(30) { containers.append(n) }
                return n
            }
            func attach(_ parent: JustNodeRef, _ n: JustNodeRef, before: JustNodeRef?) {
                mdetach(n)
                XCTAssertTrue(a.insertBefore(parent, n, ref: before))
                var arr = model[parent.p.pointee.index, default: []]
                if let bf = before, let i = arr.firstIndex(where: { $0 == bf }) { arr.insert(n, at: i) } else { arr.append(n) }
                model[parent.p.pointee.index] = arr
            }
            for step in 0..<120 {
                let parent = r.pick(containers)
                let cs = model[parent.p.pointee.index] ?? []
                switch r.int(8) {
                case 0, 1: attach(parent, fresh(), before: nil)
                case 2: if !cs.isEmpty { attach(parent, fresh(), before: r.pick(cs)) }
                case 3: if !cs.isEmpty { let c = r.pick(cs); mdetach(c); a.remove(c) }
                case 4:
                    let n = r.pick(pool); let target = r.pick(containers)
                    var cyc = false; var cur: JustNodeRef? = target
                    while let c = cur { if c == n { cyc = true; break }; cur = c.parent }
                    if cyc { XCTAssertFalse(a.insertBefore(target, n, ref: nil)) }
                    else if !n.isDocument {
                        let tcs = model[target.p.pointee.index] ?? []
                        var bf: JustNodeRef? = (r.chance(50) && !tcs.isEmpty) ? r.pick(tcs) : nil
                        if bf == n { bf = n.nextSibling }          // DOM: reference == node means its next sibling
                        attach(target, n, before: bf)
                    }
                case 5:
                    if !cs.isEmpty {
                        let old = r.pick(cs)
                        let x = fresh(), y = fresh()
                        attach(parent, x, before: old); attach(parent, y, before: old)
                        mdetach(old); a.remove(old)
                    }
                case 6:
                    if r.chance(25) {
                        let ks = cs
                        for k in ks { mdetach(k); a.remove(k) }
                        for k in ks.reversed() { attach(parent, k, before: nil) }
                    }
                default:
                    if r.chance(10) { for k in cs { mdetach(k) }; a.clearChildren(parent) }
                }
                if step % 7 == 0 { verify(a, model, pool, "round \(round) step \(step)") }
            }
            verify(a, model, pool, "round \(round) end")
            for n in pool { n.release() }
            XCTAssertEqual(a.liveNodes, 0, "round \(round) leaked")
            XCTAssertEqual(a.destroy(), 0)
        }
    }

    func testSiblingWalkIsLinear() {
        let (a, _) = makeArena()
        let ul = a.createElement(tag: a.atom("ul")), li = a.atom("li")
        for _ in 0..<20000 { let c = a.createElement(tag: li); a.appendChild(ul, c); c.release() }
        let t0 = DispatchTime.now().uptimeNanoseconds
        var n = 0
        var cur = ul.firstChild
        while let c = cur { n += 1; cur = c.sibling(offset: 1) }
        var back = ul.lastChild
        while let c = back { n += 1; back = c.previousElementSibling() }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        XCTAssertEqual(n, 40000)
        XCTAssertLessThan(ms, 300)
        ul.release()
        XCTAssertEqual(a.destroy(), 0)
    }

    func testRemoveChildAndNeighbors() {
        let (a, _) = makeArena()
        let parent = a.createElement(tag: a.atom("div")), i = a.atom("i")
        let ks = (0..<8).map { _ in a.createElement(tag: i) }
        for k in ks { a.appendChild(parent, k) }
        func nb(_ k: JustNodeRef) -> (JustNodePtr?, JustNodePtr?) { (k.previousSibling?.p, k.nextSibling?.p) }
        XCTAssertTrue(nb(ks[4]) == (ks[3].p, ks[5].p))
        a.remove(ks[4])
        XCTAssertNil(ks[4].parent)
        XCTAssertEqual(ks[4].refCount, 1)               // only our reference remains
        XCTAssertTrue(nb(ks[5]) == (ks[3].p, ks[6].p))
        a.remove(ks[0]); a.remove(ks[7])
        XCTAssertTrue(nb(ks[1]) == (nil, ks[2].p))
        XCTAssertTrue(nb(ks[6]) == (ks[5].p, nil))
        a.remove(ks[4])                                  // not a child: no change
        XCTAssertEqual(kids(parent).map { $0.p }, [1, 2, 3, 5, 6].map { ks[$0].p })
        XCTAssertEqual(parent.childCount, 5)
        for k in ks { k.release() }
        parent.release()
        XCTAssertEqual(a.liveNodes, 0)
        a.destroy()
    }

    // MARK: alloc / free / leak stress

    func testAllocFreeReusesSlotsAndInvalidatesIDs() {
        let (a, _) = makeArena()
        let tag = a.atom("x")
        var stale: [JustNodeID] = []
        for round in 0..<200 {
            var batch: [JustNodeRef] = []
            for _ in 0..<1000 { batch.append(a.createElement(tag: tag)) }
            if round == 0 { stale = batch.map { $0.id } }
            for n in batch { n.release() }
            XCTAssertEqual(a.liveNodes, 0)
        }
        XCTAssertEqual(a.slabCount, 2, "freed slots must be reused (1000 nodes need 2 slabs)")
        XCTAssertEqual(a.totalAllocated, 200_000)
        // Slots were reused and regenerated: every old ID is stale.
        let fresh = (0..<1000).map { _ in a.createElement(tag: tag) }
        for id in stale { XCTAssertNil(a.node(id)) }
        for f in fresh { XCTAssertEqual(a.node(f.id), f); XCTAssertEqual(f.id.index, f.p.pointee.index) }
        for f in fresh { f.release() }
        XCTAssertNil(a.node(.none))
        XCTAssertEqual(a.destroy(), 0)
    }

    func testDeepChainFreesIteratively() {
        let (a, _) = makeArena()
        let tag = a.atom("div")
        let top = a.createElement(tag: tag)
        var cur = top
        for _ in 0..<300_000 {
            let c = a.createElement(tag: tag)
            a.appendChild(cur, c); c.release(); cur = c
        }
        XCTAssertEqual(a.liveNodes, 300_001)
        // A survivor held by the host outlives its ancestors.
        cur.retain()
        top.release()
        XCTAssertEqual(a.liveNodes, 1)
        XCTAssertNil(cur.parent)
        XCTAssertEqual(cur.refCount, 1)
        cur.release()
        XCTAssertEqual(a.liveNodes, 0)
        a.destroy()
    }

    func testRandomOwnershipStressNoLeaks() {
        var r = RNG(s: 0xA11CE)
        let (a, _) = makeArena()
        let tags = ["a", "b", "c"].map { a.atom($0) }
        let idAtom = a.wk.id, cls = a.wk.class
        var held: [JustNodeRef] = []
        for step in 0..<60_000 {
            switch r.int(10) {
            case 0, 1, 2:
                let n = a.createElement(tag: r.pick(tags))
                if r.chance(50) {
                    let v = a.string("id\(r.int(20))"); a.setAttr(n, name: idAtom, value: v); v.release()
                }
                if r.chance(30) {
                    let v = a.string("x y\(r.int(5)) x"); a.setAttr(n, name: cls, value: v); v.release()
                }
                held.append(n)
            case 3:
                let n = a.createText("hello"); held.append(n)
            case 4, 5, 6:
                if held.count > 2 {
                    let p = r.pick(held), c = r.pick(held)
                    if p.isElement { _ = a.insertBefore(p, c, ref: r.chance(30) ? p.firstChild : nil) }
                }
            case 7: if let c = held.randomElement() { a.remove(c) }
            case 8:
                if !held.isEmpty { let i = r.int(held.count); held[i].release(); held.swapAt(i, held.count - 1); held.removeLast() }
            default:
                if let c = held.randomElement(), c.isElement {
                    let v = a.string("v"); a.setAttr(c, name: a.atom("data-\(r.int(6))"), value: v); v.release()
                    if r.chance(10) { a.clearChildren(c) }
                }
            }
            if step % 20_000 == 19_999 { XCTAssertGreaterThan(a.liveNodes, 0) }
        }
        for n in held { n.release() }
        XCTAssertEqual(a.liveNodes, 0)
        XCTAssertEqual(a.liveStrings, 0)
        XCTAssertEqual(a.liveAttrs, 0)
        XCTAssertEqual(a.liveExts, 0)
        XCTAssertEqual(a.destroy(), 0)
    }

    // MARK: attributes, text, classes

    func testAttributesOrderFirstWinsRemoveAndClassTokens() {
        let (a, _) = makeArena()
        let e = a.createElement(tag: a.atom("div"))
        let names = (0..<12).map { a.atom("a\($0)") }
        for (i, n) in names.enumerated() { let v = a.string("v\(i)"); a.setAttr(e, name: n, value: v); v.release() }
        XCTAssertEqual(e.attributeCount, 12)
        XCTAssertEqual((0..<12).map { e.attributeName(at: $0) }, names)
        let dup = a.string("dup")
        XCTAssertFalse(a.appendParsedAttr(e, name: names[3], value: dup))
        XCTAssertEqual(e.attribute(names[3])!.toString(), "v3")
        XCTAssertFalse(a.setAttr(e, name: names[3], value: dup))            // replace keeps position
        XCTAssertEqual(e.attribute(names[3])!.toString(), "dup")
        XCTAssertEqual(e.attributeName(at: 3), names[3])
        dup.release()
        XCTAssertTrue(a.removeAttr(e, name: names[0]))
        XCTAssertFalse(a.removeAttr(e, name: names[0]))
        XCTAssertEqual((0..<11).map { e.attributeName(at: $0) }, Array(names[1...]))
        let cv = a.string(" foo\tbar\nfoo  \u{2003}baz bar ")
        a.setAttr(e, name: a.wk.class, value: cv); cv.release()
        let tokens = e.classTokens().map { a.sink.name(of: $0)! }
        XCTAssertEqual(tokens, ["foo", "bar", "\u{2003}baz"])             // only ASCII whitespace separates
        XCTAssertTrue(e.hasClass(a.atom("bar")))
        XCTAssertFalse(e.hasClass(a.atom("baz")))
        let cv2 = a.string("baz"); a.setAttr(e, name: a.wk.class, value: cv2); cv2.release()
        XCTAssertTrue(e.hasClass(a.atom("baz")))
        XCTAssertFalse(e.hasClass(a.atom("foo")))
        a.removeAttr(e, name: a.wk.class)
        XCTAssertFalse(e.has(JustNodeFlag.hasClass))
        XCTAssertFalse(e.hasClass(a.atom("baz")))
        let idv = a.string("main"); a.setAttr(e, name: a.wk.id, value: idv); idv.release()
        XCTAssertEqual(e.idAtom, a.atom("main"))
        let empty = a.string(""); a.setAttr(e, name: a.wk.id, value: empty); empty.release()
        XCTAssertEqual(e.idAtom, 0)
        let lv = a.string("en"); a.setAttr(e, name: a.wk.xmlLang, value: lv); lv.release()
        XCTAssertTrue(e.has(JustNodeFlag.hasLang))
        e.release()
        XCTAssertEqual(a.liveStrings, 0)
        XCTAssertEqual(a.destroy(), 0)
    }

    func testTextAppendInPlaceAndWidening() {
        let (a, _) = makeArena()
        let t = a.createText("ab")
        let before = t.data!.h
        for _ in 0..<100 { "cd".utf8.withContiguousStorageIfAvailable { a.appendData(t, latin1: $0) } }
        XCTAssertEqual(t.data!.count, 202)
        XCTAssertFalse(t.data!.isWide)
        _ = before
        let grown = t.data!.h
        "x".utf8.withContiguousStorageIfAvailable { a.appendData(t, latin1: $0) }
        XCTAssertEqual(t.data!.h, grown, "append with spare capacity stays in place")
        Array("\u{4E2D}".utf16).withUnsafeBufferPointer { a.appendData(t, utf16: $0) }
        XCTAssertTrue(t.data!.isWide)
        XCTAssertEqual(t.data!.count, 204)
        XCTAssertTrue(t.data!.toString().hasPrefix("abcdcd") && t.data!.toString().hasSuffix("x\u{4E2D}"))
        // A shared string is not mutated in place.
        let shared = t.data!.retain()
        "y".utf8.withContiguousStorageIfAvailable { a.appendData(t, latin1: $0) }
        XCTAssertEqual(shared.count, 204)
        XCTAssertEqual(t.data!.count, 205)
        shared.release()
        t.release()
        XCTAssertEqual(a.liveStrings, 0)
        a.destroy()
    }

    // MARK: id map, scope flags, shadow, hooks

    func testIDMapMatchesScanUnderSurgery() {
        var r = RNG(s: 0x1D)
        let (a, _) = makeArena()
        let div = a.atom("div")
        let docs = [a.createDocument(), a.createDocument()]
        var pool: [JustNodeRef] = []
        var containers: [JustNodeRef] = docs
        for _ in 0..<400 {
            let e = a.createElement(tag: div, ownerDocument: r.pick(docs))
            if r.chance(70) { let v = a.string("i\(r.int(15))"); a.setAttr(e, name: a.wk.id, value: v); v.release() }
            pool.append(e); if r.chance(40) { containers.append(e) }
        }
        func scan(_ root: JustNodeRef, _ atom: UInt32) -> JustNodeRef? {
            var c: JustNodeRef? = root
            while let n = c { if n.isElement && n.idAtom == atom { return n }; c = n.nextInPreOrder(root: root) }
            return nil
        }
        func check(_ label: String) {
            for d in docs {
                for i in 0..<15 {
                    let at = a.atom("i\(i)")
                    XCTAssertEqual(a.getElementById(root: d, atom: at), scan(d, at), "\(label) i\(i)")
                }
                var count = 0, c: JustNodeRef? = d
                while let n = c { if n.isElement && n.idAtom != 0 { count += 1 }; c = n.nextInPreOrder(root: d) }
                XCTAssertEqual(a.idMapCount(root: d), count, label)
            }
            for n in pool {
                XCTAssertEqual(n.has(JustNodeFlag.inIDScope), n.root.isDocument, label)
                XCTAssertEqual(n.isConnected, n.root.isDocument, label)
            }
        }
        for step in 0..<3000 {
            let n = r.pick(pool)
            switch r.int(6) {
            case 0, 1, 2:
                let p = r.pick(containers)
                if p != n { _ = a.insertBefore(p, n, ref: r.chance(30) ? p.firstChild : nil) }
            case 3: a.remove(n)
            case 4:
                if r.chance(50) { let v = a.string("i\(r.int(15))"); a.setAttr(n, name: a.wk.id, value: v); v.release() }
                else { a.removeAttr(n, name: a.wk.id) }
            default: a.clearChildren(r.pick(containers))
            }
            if step % 50 == 0 { check("step \(step)") }
        }
        check("end")
        for n in pool { n.release() }
        for d in docs { d.release() }
        XCTAssertEqual(a.liveNodes, 0)
        XCTAssertEqual(a.liveIDMaps, 0)
        XCTAssertEqual(a.destroy(), 0)
    }

    func testSurvivorsOfFreedDocumentLoseScope() {
        let (a, _) = makeArena()
        let doc = a.createDocument()
        let e = a.createElement(tag: a.atom("p"), ownerDocument: doc)
        let v = a.string("k"); a.setAttr(e, name: a.wk.id, value: v); v.release()
        a.appendChild(doc, e)
        XCTAssertTrue(e.isConnected); XCTAssertEqual(e.ownerDocument, doc)
        XCTAssertEqual(a.getElementById(root: doc, atom: a.atom("k")), e)
        doc.release()                                   // e survives (we hold e's creation ref)
        XCTAssertNil(e.parent)
        XCTAssertFalse(e.isConnected)
        XCTAssertFalse(e.has(JustNodeFlag.inIDScope))
        XCTAssertNil(e.ownerDocument, "freed document must not resolve")
        e.release()
        XCTAssertEqual(a.destroy(), 0)
    }

    func testAdoptionAndShadowRootConnectedness() {
        let (a, _) = makeArena()
        let d1 = a.createDocument(), d2 = a.createDocument()
        let host = a.createElement(tag: a.atom("div"), ownerDocument: d1)
        let sr = a.createShadowRoot(ownerDocument: d1)
        let inner = a.createElement(tag: a.atom("span"), ownerDocument: d1)
        let iv = a.string("deep"); a.setAttr(inner, name: a.wk.id, value: iv); iv.release()
        a.appendChild(sr, inner)
        XCTAssertTrue(a.setShadowRoot(host: host, root: sr))
        XCTAssertFalse(a.setShadowRoot(host: host, root: sr))
        XCTAssertEqual(sr.refCount, 2)
        XCTAssertEqual(host.shadowRoot, sr); XCTAssertEqual(sr.shadowHost, host)
        XCTAssertFalse(inner.isConnected)
        XCTAssertEqual(a.getElementById(root: sr, atom: a.atom("deep")), inner)
        a.appendChild(d1, host)
        XCTAssertTrue(host.isConnected); XCTAssertTrue(sr.isConnected); XCTAssertTrue(inner.isConnected)
        a.appendChild(d2, host)                         // move to another document
        XCTAssertEqual(host.ownerDocument, d2); XCTAssertEqual(inner.ownerDocument, d2)
        XCTAssertTrue(inner.isConnected)
        XCTAssertNil(a.getElementById(root: d2, atom: a.atom("deep")), "shadow ids stay in the shadow root")
        a.remove(host)
        XCTAssertFalse(inner.isConnected); XCTAssertFalse(sr.isConnected)
        // cycles and bad parents are refused
        XCTAssertFalse(a.appendChild(inner, inner))
        XCTAssertFalse(a.appendChild(d1, d2))
        XCTAssertFalse(a.appendChild(a.createText("t"), inner))
        let frag = a.createFragment()
        a.appendChild(frag, host)
        XCTAssertFalse(a.appendChild(host, frag.firstChild!) )   // host into itself
        a.removeShadowRoot(host: host)
        XCTAssertNil(host.shadowRoot); XCTAssertNil(sr.shadowHost)
        sr.release(); inner.release(); host.release(); frag.release(); d1.release(); d2.release()
        a.destroy()
    }

    private static nonisolated(unsafe) var freed = 0
    func testWillFreeHookRunsOnReleaseAndDestroy() {
        let (a, _) = makeArena()
        DOMArenaTests.freed = 0
        a.setWillFree(ctx: nil) { _, _ in DOMArenaTests.freed += 1 }
        let root = a.createElement(tag: a.atom("a"))
        for _ in 0..<9 { let c = a.createElement(tag: a.atom("b")); a.appendChild(root, c); c.release() }
        root.release()
        XCTAssertEqual(DOMArenaTests.freed, 10)
        let live = a.createElement(tag: a.atom("a"))
        let w = JustNodeRef(live.p)
        w.ensureExt().pointee.quirks = 1
        XCTAssertEqual(a.liveExts, 1)
        XCTAssertEqual(a.destroy(), 1)                  // one leaked ref reported
        XCTAssertEqual(DOMArenaTests.freed, 11)
    }

    func testDoctypeAndDocumentPosition() {
        let (a, _) = makeArena()
        let n = a.string("html"), pid = a.string(""), sid = a.string("")
        let dt = a.createDoctype(name: n, publicId: pid, systemId: sid)
        n.release(); pid.release(); sid.release()
        XCTAssertEqual(dt.domNodeType, 10)
        XCTAssertEqual(dt.attribute(a.wk.name)!.toString(), "html")
        XCTAssertEqual(JustNodeRef(a.createShadowRoot().p).domNodeType, 11)
        let r = a.createElement(tag: a.atom("r"))
        let x = a.createElement(tag: a.atom("x")), y = a.createElement(tag: a.atom("y")), z = a.createElement(tag: a.atom("z"))
        a.appendChild(r, x); a.appendChild(r, y); a.appendChild(x, z)
        XCTAssertEqual(x.compareTreeOrder(y), -1)
        XCTAssertEqual(z.compareTreeOrder(y), -1)
        XCTAssertEqual(y.compareTreeOrder(z), 1)
        XCTAssertEqual(r.compareTreeOrder(z), -1)
        XCTAssertEqual(z.compareTreeOrder(x), 1)
        XCTAssertEqual(z.compareTreeOrder(z), 0)
    }
}
