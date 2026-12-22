// IDLLazyParityTests — DOM-17 (WD-15): lazy vs eager parity and memory budgets for the WHOLE generated web surface
// (`justIDLTable_Web` + the host globals `justInstallWebSurface` adds: atob/btoa, performance/crypto, localStorage/
// sessionStorage, the Window [Global] rows). A lazy window realm (the default) must be indistinguishable from an eager
// one (`JUST_IDL_EAGER=1`: every interface materialised and every prototype reified at install) for every global and
// every interface: own keys and their order, descriptors, [[Prototype]] chains, and `name` / `length` of every
// function, also after partial observation orders (touch a member first, then ownKeys; chain walk first; delete /
// define / freeze first; ...). Budgets: bytes and live objects of a fresh window realm, lazy vs eager, against the
// JUST_ENGINE.md §9c rows. (DOM-15's IDLLazyGlobalTests does the same on the small BindingsTest table.)

import XCTest
@testable import Just

final class IDLLazyParityTests: XCTestCase {

    // MARK: - Realms

    private final class Realm {
        let rt: JustRuntime
        let ctx: JustContext
        var h: JustHeapPtr { rt.heap }
        var g: UnsafeMutablePointer<JustObject> { h.pointee.realm.pointee.global }
        init(eager: Bool, scope: JustGlobalScope = .window) {
            var o = JustOptions(); o.globalScope = scope
            if eager { setenv("JUST_IDL_EAGER", "1", 1) } else { unsetenv("JUST_IDL_EAGER") }
            defer { unsetenv("JUST_IDL_EAGER") }
            rt = JustRuntime(options: o)
            ctx = rt.newContext()
        }
        deinit { rt.teardown() }
        func a(_ s: String) -> JustAtom { justAtom(h, s) }
        func js(_ src: String) -> String { show(ctx.eval(source: src, filename: "t.js")) }
        func show(_ v: JustValue) -> String {
            defer { justFree(h, v) }
            if v.isException {
                let e = justTakeException(h); defer { justFree(h, e) }
                guard e.isObj else { return "!" + (justToSwiftString(h, e) ?? "?") }
                let m = justGet(h, e.objPtr, JA.message); defer { justFree(h, m) }
                return "!" + (justToSwiftString(h, m) ?? "?")
            }
            return describeValue(v)
        }
        var cache: UnsafeMutablePointer<JustIDLRealmCache> { justIDLCacheOrDie(h) }

        /// A stable name for an object both realms can compare: interface objects, prototypes, iterator prototypes,
        /// the global, the intrinsics the surface links to; other objects by class.
        func label(_ o: UnsafeMutablePointer<JustObject>) -> String {
            let c = cache
            let bits = JustValue.obj(o).bits
            for id in 0..<c.pointee.count {
                let n = c.pointee.rows[id].name.description
                if c.pointee.ctors[id].isObj && c.pointee.ctors[id].bits == bits { return "I(\(n))" }
                if c.pointee.protos[id].isObj && c.pointee.protos[id].bits == bits { return "P(\(n))" }
                if c.pointee.iterProtos[id].isObj && c.pointee.iterProtos[id].bits == bits { return "IterP(\(n))" }
            }
            if o == g { return "global" }
            let intr: [(JustIntrinsic, String)] = [(.objectProto, "%Object.prototype%"), (.functionProto, "%Function.prototype%"),
                                                   (.iteratorProto, "%IteratorPrototype%"), (.asyncIteratorProto, "%AsyncIteratorPrototype%"),
                                                   (.errorProto, "%Error.prototype%"), (.arrayProto, "%Array.prototype%")]
            for (i, s) in intr where justIntrinsicObject(h, i) == o { return s }
            return "obj#\(o.pointee.classID)"
        }
        func protoLabel(_ o: UnsafeMutablePointer<JustObject>) -> String {
            let p = justGetPrototypeOf(h, o)
            defer { justFree(h, p) }
            return p.isObj ? label(p.objPtr) : (p.isNull ? "null" : "?")
        }
        func ownValue(_ o: UnsafeMutablePointer<JustObject>, _ k: JustAtom) -> String {
            var d = JustPropDesc()
            guard justGetOwn(h, o, k, &d) > 0 else { return "-" }
            defer { justFreePropDesc(h, &d) }
            return d.flags & (JP.hasGet | JP.hasSet) != 0 ? "acc" : describeValue(d.value)
        }
        /// Values as text: primitives, functions by label or name / length / [[Prototype]], objects by label.
        func describeValue(_ v: JustValue) -> String {
            if v.isUndefined { return "undefined" }
            if v.isNull { return "null" }
            if v.isBool { return v.boolValue ? "true" : "false" }
            if v.isObj {
                let o = v.objPtr
                let l = label(o)
                if !l.hasPrefix("obj#") { return l }
                if justIsCallable(h, v) {
                    return "fn(" + ownValue(o, JA.name) + "/" + ownValue(o, JA.length) + " ^" + protoLabel(o) + ")"
                }
                return l + " ^" + protoLabel(o)
            }
            if v.isString { return "'" + (justToSwiftString(h, v) ?? "?") + "'" }
            if v.isSymbol { return "sym" }
            return justToSwiftString(h, v) ?? "?"
        }
        /// [[Prototype]], extensibility, then own keys in order with their descriptors (materialises: ownKeys + gOPD).
        func describe(_ o: UnsafeMutablePointer<JustObject>) -> [String] {
            var l = JustValueList(ptr: nil, count: 0, cap: 0)
            _ = justOwnKeys(h, o, [.strings, .symbols], &l)
            defer { justListFree(h, &l) }
            var out = ["^" + protoLabel(o) + (justIsExtensible(h, o) != 0 ? "" : " !ext")]
            for i in 0..<l.count {
                let k = justToPropertyKey(h, l.ptr![i])
                var d = JustPropDesc()
                guard justGetOwn(h, o, k, &d) > 0 else { out.append("\(justAtomToSwiftString(h, k)):absent"); continue }
                defer { justFreePropDesc(h, &d) }
                let f = d.flags
                var s = justAtomToSwiftString(h, k) + ":" + (f & JP.configurable != 0 ? "C" : "-") + (f & JP.enumerable != 0 ? "E" : "-")
                if f & (JP.hasGet | JP.hasSet) != 0 {
                    s += " get=" + describeValue(d.getter) + " set=" + describeValue(d.setter)
                } else {
                    s += (f & JP.writable != 0 ? "W" : "-") + " " + describeValue(d.value)
                }
                out.append(s)
            }
            return out
        }
        /// The whole observable surface: global (+ its proto chain), then per interface its object, prototype,
        /// iterator prototype when made, and a fresh plain wrapper (its [LegacyUnforgeable] own members).
        func snapshot() -> [String] {
            var out = ["global:"] + describe(g)
            var p = justGetPrototypeOf(h, g)
            while p.isObj {
                let o = p.objPtr
                out += ["global chain \(label(o)):"] + describe(o)
                let n = justGetPrototypeOf(h, o); justFree(h, p); p = n
            }
            justFree(h, p)
            let c = cache
            for id in 0..<c.pointee.count {
                let row = justIDLInterfaceRow(c, id)
                let name = row.pointee.name.description
                if row.pointee.flags & JustIDLFlags.noInterfaceObject == 0 {
                    let iv = justIDLInterfaceObject(h, id)          // borrowed (the realm cache owns it)
                    out += ["\(name):"] + describe(iv.objPtr)
                }
                if row.pointee.flags & (JustIDLFlags.namespace | JustIDLFlags.callbackInterface) != 0 { continue }
                out += ["\(name).prototype:"] + describe(justIDLPrototype(h, id))
                if c.pointee.iterProtos[id].isObj { out += ["\(name) Iterator:"] + describe(c.pointee.iterProtos[id].objPtr) }
                let w = justIDLNewWrapper(h, id, payload: nil, cls: c.pointee.plainClass)
                out += ["new \(name):"] + describe(w.objPtr)
                justFree(h, w)
            }
            return out
        }
        /// The web surface's lazy entries left on the global. The ECMAScript namespace globals
        /// keep their own installation policy in both IDL modes.
        var lazyLeft: Int {
            let s = g.pointee.shape
            var n = 0
            for i in 0..<s.pointee.count where UInt32(justShapePropFlags(s, i)) & JP.kindMask == JP.kindLazy {
                let name = justShapeKeyAt(s, i)
                if name != 0 && name != JA.Intl && name != JA.WebAssembly { n += 1 }
            }
            return n
        }
        func hasLazyGlobal(_ atom: JustAtom) -> Bool {
            let shape = g.pointee.shape
            let i = justShapeFind(shape, atom)
            return i >= 0 && UInt32(justShapePropFlags(shape, i)) & JP.kindMask == JP.kindLazy
        }
        var intlLazy: Bool { hasLazyGlobal(JA.Intl) }
        /// `Intl`, then each of its constructors / functions and their prototypes (materialises Intl).
        func intlSurface() -> [String] {
            let iv = justGet(h, g, a("Intl")); defer { justFree(h, iv) }
            guard iv.isObj else { return ["Intl not an object"] }
            var out = ["Intl:"] + describe(iv.objPtr)
            let names = js("Object.getOwnPropertyNames(Intl).filter(k => typeof Intl[k] === 'function').join()")
            for n in names.dropFirst().dropLast().split(separator: ",").map(String.init) {
                let f = justGet(h, iv.objPtr, a(n)); defer { justFree(h, f) }
                guard f.isObj else { continue }
                out += ["Intl.\(n):"] + describe(f.objPtr)
                let p = justGet(h, f.objPtr, a("prototype")); defer { justFree(h, p) }
                if p.isObj { out += ["Intl.\(n).prototype:"] + describe(p.objPtr) }
            }
            return out
        }
        func protoPending(_ name: String) -> Bool {
            let p = cache.pointee.protos[justIDLInterfaceID(h, name)]
            return p.isObj && p.objPtr.pointee.flags & JustObjFlags.membersPending != 0
        }
    }

    // MARK: - Parity harness

    /// Applies `touch` to a lazy and an eager window realm (mutations too), then compares the touch results and the
    /// full surfaces. Returns the lazy realm's lazy entries left after the touch (before the snapshot).
    @discardableResult
    private func check(_ kind: String, scope: JustGlobalScope = .window, file: StaticString = #filePath, line: UInt = #line,
                       _ touch: (Realm) -> String) -> Int {
        let lazy = Realm(eager: false, scope: scope), eager = Realm(eager: true, scope: scope)
        XCTAssertEqual(eager.lazyLeft, 0, "\(kind): the eager realm has no lazy entry", file: file, line: line)
        let rl = touch(lazy), re = touch(eager)
        XCTAssertEqual(rl, re, "\(kind): touch result", file: file, line: line)
        let left = lazy.lazyLeft
        let sl = lazy.snapshot(), se = eager.snapshot()
        XCTAssertGreaterThan(sl.count, 1000, "\(kind): surface walked", file: file, line: line)
        XCTAssertEqual(sl.count, se.count, "\(kind): surface size", file: file, line: line)
        var shown = 0
        for (x, y) in zip(sl, se) where x != y {
            XCTFail("\(kind): lazy \(x) != eager \(y)", file: file, line: line)
            shown += 1; if shown == 5 { break }
        }
        XCTAssertEqual(lazy.lazyLeft, 0, "\(kind): snapshot materialised everything", file: file, line: line)
        return left
    }

    func testFreshWindowSurfaceIsIdentical() {
        let left = check("fresh") { _ in "" }
        XCTAssertGreaterThan(left, 60, "the fresh lazy realm has its interface names as lazy entries")
    }

    func testFreshWorkerSurfaceIsIdentical() {
        check("worker", scope: .worker) { _ in "" }
    }

    // MARK: Intl (BLT-33)

    func testIntlIsIdentical() {
        // Intl stays a lazy global in both realms (JUST_IDL_EAGER covers the IDL table only); its surface must not
        // depend on the realm's IDL mode nor on what touched it first.
        let base = Realm(eager: true)
        XCTAssertTrue(base.intlLazy, "eager IDL install leaves Intl lazy")
        let ref = base.intlSurface()
        XCTAssertFalse(base.intlLazy)
        XCTAssertGreaterThan(ref.count, 100, "Intl surface walked")
        let touches: [(String, Bool, String)] = [
            ("untouched lazy", false, ""), ("untouched eager", true, ""),
            ("format first", false, "new Intl.NumberFormat('en').format(1234.5)"),
            ("global ownKeys first", false, "Object.getOwnPropertyNames(window).length"),
            ("localeCompare first", true, "'a'.localeCompare('b')"),
        ]
        for (kind, eager, src) in touches {
            let r = Realm(eager: eager)
            XCTAssertTrue(r.intlLazy, "\(kind): Intl starts lazy")
            if !src.isEmpty { _ = r.js(src) }
            let s = r.intlSurface()
            XCTAssertEqual(s.count, ref.count, "\(kind): Intl surface size")
            for (x, y) in zip(s, ref) where x != y { XCTFail("\(kind): \(x) != \(y)"); break }
        }
    }

    func testWebAssemblyStaysLazyInBothIDLModes() {
        for eager in [false, true] {
            let realm = Realm(eager: eager)
            XCTAssertTrue(realm.hasLazyGlobal(JA.WebAssembly), "WebAssembly starts lazy in both IDL modes")
            XCTAssertEqual(realm.js("typeof WebAssembly.Module"), "'function'")
            XCTAssertFalse(realm.hasLazyGlobal(JA.WebAssembly), "access materializes the WebAssembly namespace")
        }
    }

    // MARK: Partial observation orders

    func testMemberDescriptorFirstThenOwnKeys() {
        check("gOPD member, then ownKeys") { r in
            r.js("""
            (() => { const d = Object.getOwnPropertyDescriptor(URL.prototype, 'href');
              return [typeof d.get, typeof d.set, d.enumerable, d.configurable, d.get.name, d.get.length,
                      Object.getOwnPropertyNames(URL.prototype).join()].join('|') })()
            """)
        }
    }

    func testOwnKeysFirstThenMembers() {
        check("ownKeys, then members") { r in
            r.js("Object.getOwnPropertyNames(Headers.prototype).join() + '|' + Headers.prototype.append.length + Headers.prototype.append.name")
        }
    }

    func testChainWalkFirstThenParentObservation() {
        check("instance chain walk first") { r in
            r.js("""
            (() => { const e = new CustomEvent('x', { detail: 1 });
              return [e.type, e.detail, e.bubbles, typeof e.stopPropagation, Object.getOwnPropertyNames(Event.prototype).length,
                      Object.getOwnPropertyNames(CustomEvent.prototype).join()].join('|') })()
            """)
        }
    }

    func testChainWalkMissOnly() {
        check("chain walk miss") { r in r.js("const u = new URL('http://a.test/p?q=1'); [u.nope, u.search, u.searchParams.get('q')].join('|')") }
    }

    func testInAndHasOwnPropertyFirst() {
        check("in / hasOwnProperty") { r in
            r.js("['Event' in window, window.hasOwnProperty('Blob'), 'append' in Headers.prototype, Headers.prototype.hasOwnProperty('get'), Object.keys(window).length > 0].join()")
        }
    }

    func testForInWindowFirst() {
        check("for-in window") { r in r.js("var n = 0; for (var k in window) n++; n > 0") }
    }

    func testDeleteGlobalsFirst() {
        check("delete") { r in
            r.js("[delete window.Blob, delete window.atob, delete window.localStorage, delete window.performance, typeof Blob, typeof atob].join()")
        }
    }

    func testDefineAndAssignFirst() {
        check("define / assign") { r in
            r.js("""
            Headers.prototype.extra = 1; Object.defineProperty(window, 'Response', { value: 5 }); URLSearchParams = 7;
            crypto = 1; performance = 2; [Response, URLSearchParams, typeof crypto, performance, Headers.prototype.extra].join()
            """)
        }
    }

    func testFreezeFirst() {
        check("freeze") { r in
            r.js("Object.freeze(Event.prototype); Object.freeze(TextEncoder); [Object.isFrozen(Event.prototype), Object.isFrozen(TextEncoder)].join()")
        }
    }

    func testSetPrototypeFirst() {
        check("setPrototypeOf") { r in
            r.js("Object.setPrototypeOf(DOMException.prototype, null); Object.getPrototypeOf(AbortSignal) === EventTarget")
        }
    }

    func testHostGlobalsFirst() {
        check("host globals") { r in
            r.js("[typeof atob, btoa('a'), typeof localStorage, typeof sessionStorage, typeof performance.now, typeof crypto.getRandomValues, typeof window, self === window].join()")
        }
    }

    func testIteratorsFirst() {
        check("iterators") { r in
            r.js("""
            (() => { const it = new Headers([['a', '1']]).entries(); const p = Object.getPrototypeOf(it);
              return [Object.prototype.toString.call(it), Object.getOwnPropertyNames(p).join(), [...new URLSearchParams('x=1&y=2').keys()].join()].join('|') })()
            """)
        }
    }

    func testEveryGlobalReadInShuffledOrder() {
        check("all reads, shuffled") { r in
            let keys = r.js("Object.getOwnPropertyNames(window).join()")   // materialises the global first (eager / lazy alike)
            _ = keys
            var rng = SplitMix(seed: 17)
            let names = (0..<r.cache.pointee.count).map { r.cache.pointee.rows[$0].name.description }.shuffled(using: &rng)
            return names.map { r.js("typeof globalThis['\($0)']") }.joined(separator: ",")
        }
    }

    func testIdentifierReadsOnlyLeaveTheRestLazy() {
        // Only the read names materialise; the rest stay lazy until the snapshot, which then agrees with eager.
        let lazy = Realm(eager: false)
        let before = lazy.lazyLeft
        XCTAssertEqual(lazy.js("typeof Event + typeof Headers"), "'functionfunction'")
        XCTAssertEqual(lazy.lazyLeft, before - 2)
        XCTAssertTrue(lazy.protoPending("Headers") || !lazy.cache.pointee.protos[justIDLInterfaceID(lazy.h, "Headers")].isObj)
        check("identifier reads") { r in r.js("typeof Event + typeof Headers") }
    }

    func testEachInterfaceTouchedAloneByEachKind() {
        // For a sample of interfaces, each first-touch kind on its own, then the whole surface.
        for n in ["Event", "AbortController", "Blob", "URL", "TextDecoder", "Storage", "Location"] {
            check("\(n) proto gOPD") { r in r.js("Object.getOwnPropertyNames(Object.getOwnPropertyDescriptor(window, '\(n)').value.prototype).length") }
            check("\(n) proto chain") { r in r.js("var p = \(n).prototype, s = ''; while (p) { s += (p.constructor && p.constructor.name) + '>'; p = Object.getPrototypeOf(p) } s") }
        }
    }

    // MARK: - Budgets (JUST_ENGINE.md §9c)

    private struct Cost { var objects: Int; var bytes: Int; var keys: Int }

    private func freshCost(_ scope: JustGlobalScope, eager: Bool) -> Cost {
        var o = JustOptions(); o.globalScope = scope
        if eager { setenv("JUST_IDL_EAGER", "1", 1) } else { unsetenv("JUST_IDL_EAGER") }
        defer { unsetenv("JUST_IDL_EAGER") }
        let rt = JustRuntime(options: o)
        defer { rt.teardown() }
        let h = rt.heap
        return Cost(objects: h.pointee.liveObjects, bytes: justMemoryUsed(h), keys: justShapeStats(h).keyCapacity)
    }

    func testFreshWindowRealmBudget() {
        _ = freshCost(.window, eager: false); _ = freshCost(.window, eager: true)        // warm
        let none = freshCost(.none, eager: false)
        let lazy = freshCost(.window, eager: false), eager = freshCost(.window, eager: true)
        let n = justIDLTable_Web.interfaces.count
        let lo = lazy.objects - none.objects, lb = lazy.bytes - none.bytes
        let eo = eager.objects - none.objects, eb = eager.bytes - none.bytes
        print("DOM-17 fresh window realm over the core realm (\(n) interfaces): lazy +\(lo) objects +\(lb) B +\(lazy.keys - none.keys) key slots; eager +\(eo) objects +\(eb) B +\(eager.keys - none.keys) key slots; lazy/eager bytes \(String(format: "%.1f%%", 100 * Double(lb) / Double(max(eb, 1))))")
        // §9c "untouched interface: 0 bytes beyond its static table entry": a lazy window realm makes the [Global]
        // interface's chain (Window.prototype + its ancestors, the global's [[Prototype]]) and nothing per interface.
        XCTAssertLessThanOrEqual(lo, 8, "lazy install makes only the global's prototype chain")
        XCTAssertLessThan(lb, eb / 4, "lazy is a small fraction of eager")
        // Per untouched interface: its global shape entry (+ the realm cache row copy), well under a materialised one.
        XCTAssertLessThanOrEqual(lb / n, 512, "per untouched interface")
        // §9c "fresh +dom runtime RSS ≤ the §11b 8 MB row": the whole eager surface stays under it too.
        XCTAssertLessThan(lazy.bytes, 8 << 20)
        XCTAssertLessThan(eager.bytes, 8 << 20)
    }

    func testMaterialisedAndReifiedInterfaceBudgets() {
        // §9c: a materialised interface (object + prototype + shape, members unreified) ≤ 512 B; a reified
        // prototype ≤ 48 B per member + 512 B. Measured per interface on a fresh lazy realm. Function objects are
        // counted apart (96 B each on arm64): statics are made with the interface object, members at reify; the §9c
        // rows budget the object / prototype / slots / shape entries, which is what is asserted. Accessor functions
        // share a fixed-size cell containing the getter and setter references. Count that cell with the functions.
        var worstMat = (0, ""), worstReify = (0.0, "")
        var rows: [String] = []
        let names: [String] = {
            let r = Realm(eager: false)
            return (0..<r.cache.pointee.count).compactMap { id -> String? in
                let row = justIDLInterfaceRow(r.cache, id)
                guard row.pointee.flags & (JustIDLFlags.noInterfaceObject | JustIDLFlags.namespace | JustIDLFlags.callbackInterface) == 0,
                      row.pointee.exposed & JustIDLExposed.window != 0 || row.pointee.exposed == 0 else { return nil }
                return row.pointee.name.description
            }
        }()
        for name in names {
            let r = Realm(eager: false)
            let h = r.h
            _ = r.js("0")
            let id = justIDLInterfaceID(h, name)
            let parent = Int(r.cache.pointee.rows[id].parent)
            if parent >= 0 { _ = justIDLInterfaceObject(h, parent) }     // ancestors made first (borrowed)
            // One member function's cost (a native function object + its name/length), to split the reify cost.
            let f0 = justMemoryUsed(h)
            let fv = justNewNative(h, dom17Nop, name: JA.name, length: 0, flags: [])
            let fnBytes = justMemoryUsed(h) - f0
            justFree(h, fv)
            let b0 = justMemoryUsed(h), o0 = h.pointee.liveObjects
            _ = justIDLInterfaceObject(h, id)                              // interface object + prototype, unreified
            let b1 = justMemoryUsed(h), o1 = h.pointee.liveObjects
            let statics = max(0, o1 - o0 - 2)      // static operations are defined with the interface object (eager)
            var l = JustValueList(ptr: nil, count: 0, cap: 0)
            _ = justOwnKeys(h, justIDLPrototype(h, id), [.strings, .symbols], &l)   // own observation: reify all
            let members = l.count
            let prototypeShape = justIDLPrototype(h, id).pointee.shape
            let accessorCount = (0..<prototypeShape.pointee.count).count {
                UInt32(justShapePropFlags(prototypeShape, $0)) & JP.kindMask == JP.kindAccessor
            }
            let accessorBytes = accessorCount * justSizeClassSize(justSizeClass(MemoryLayout<JustAccessor>.stride))
            justListFree(h, &l)
            let b2 = justMemoryUsed(h), fns = h.pointee.liveObjects - o1
            let ifaceBytes = b1 - b0 - statics * fnBytes
            let perMember = members > 0 ? Double(b2 - b1 - 512 - fns * fnBytes - accessorBytes) / Double(members) : 0
            rows.append("\(name): materialise \(b1 - b0) B (\(statics) static functions); reify \(b2 - b1) B / \(members) members / \(fns) functions (\(fnBytes) B each)")
            if ifaceBytes > worstMat.0 { worstMat = (ifaceBytes, name) }
            if perMember > worstReify.0 { worstReify = (perMember, name) }
        }
        print("DOM-17 per-interface costs:\n  " + rows.joined(separator: "\n  "))
        print("DOM-17 worst materialise \(worstMat.0) B (\(worstMat.1)); worst reify \(String(format: "%.1f", worstReify.0)) B/member over 512 B + the member functions (\(worstReify.1))")
        XCTAssertLessThanOrEqual(worstMat.0, 512, "§9c: materialised interface ≤ 512 B, eager static functions aside (\(worstMat.1))")
        XCTAssertLessThanOrEqual(worstReify.0, 48, "§9c: reified prototype ≤ 48 B per member (slot + shape entry) + 512 B, member function objects aside (\(worstReify.1))")
    }

    func testPageTouchingNInterfacesBudget() {
        // §9c: a page touching N interfaces costs ≤ fresh + N × 4 KB.
        let r = Realm(eager: false)
        _ = r.js("0")
        let b0 = justMemoryUsed(r.h)
        let touched = ["Event", "CustomEvent", "EventTarget", "AbortController", "AbortSignal", "URL", "URLSearchParams",
                       "Headers", "Blob", "TextEncoder", "TextDecoder", "DOMException"]
        _ = r.js("[" + touched.map { "Object.getOwnPropertyNames(\($0).prototype).length" }.joined(separator: ",") + "].join()")
        let used = justMemoryUsed(r.h) - b0
        print("DOM-17 page touching \(touched.count) interfaces (reified): +\(used) B (budget \(touched.count * 4096) B)")
        XCTAssertLessThanOrEqual(used, touched.count * 4096)
    }
}

/// A member-sized native function (its cost splits a prototype's reify cost into functions vs slots + shape).
private let dom17Nop: JustNativeFn = { _, _, _, _, _ in JustValue.undefined.bits }

/// Deterministic generator for the shuffled-order test.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
