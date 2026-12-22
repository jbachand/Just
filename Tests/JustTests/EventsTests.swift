// EventsTests — BRG-06. EventTarget / Event / CustomEvent / the UI event family (DOM/Events*.swift, DOM/UIEvents.swift,
// Tools/just-idl/Overlay/brg06.idl). WPT dom/events basics written as Swift tests over a FAKE event path provider
// (a tree of `new EventTarget()` objects linked from JS with __link / __shadow / __window), event handler attribute
// ordering and return values through the Swift helper, trusted host events, signal hooks, listener retention / leaks.

import XCTest
@testable import Just

/// A fake tree: parent links, shadow roots (open / closed, with a host), one window. Values are borrowed (the test's
/// JS globals keep them alive).
nonisolated final class FakeEventTree: JustEventPathProvider {
    var parentOf: [UInt64: UInt64] = [:]
    var shadowHost: [UInt64: UInt64] = [:]       // shadow root -> host
    var closed: Set<UInt64> = []
    var windows: Set<UInt64> = []
    var known: Set<UInt64> = []

    func root(_ t: UInt64) -> UInt64 { var r = t; while let p = parentOf[r] { r = p }; return r }
    func isShadowRoot(_ t: UInt64) -> Bool { shadowHost[t] != nil }
    /// Shadow-including inclusive ancestors of `b` contain `a`.
    func shadowIncludingAncestor(_ a: UInt64, of b: UInt64) -> Bool {
        var x: UInt64? = b
        while let c = x {
            if c == a { return true }
            x = parentOf[c] ?? shadowHost[c]
        }
        return false
    }

    func parent(_ h: JustHeapPtr, of target: JustValue, event: JustEventImpl) -> JustValue {
        let t = target.bits
        if windows.contains(t) { return .null }
        if let host = shadowHost[t] {
            if !event.composed, let first = event.path.first, root(first.invocationTarget.bits) == t { return .null }
            return justDupped(JustValue(bits: host))
        }
        if let p = parentOf[t] { return justDupped(JustValue(bits: p)) }
        return .null
    }
    func isNode(_ h: JustHeapPtr, _ t: JustValue) -> Bool { known.contains(t.bits) && !windows.contains(t.bits) }
    func isWindow(_ h: JustHeapPtr, _ t: JustValue) -> Bool { windows.contains(t.bits) }
    func isInShadowTree(_ h: JustHeapPtr, _ t: JustValue) -> Bool { isShadowRoot(root(t.bits)) }
    func isClosedShadowRoot(_ h: JustHeapPtr, _ t: JustValue) -> Bool { closed.contains(t.bits) }
    func rootIsClosedShadowRoot(_ h: JustHeapPtr, _ t: JustValue) -> Bool { closed.contains(root(t.bits)) }
    func rootOf(_ h: JustHeapPtr, _ node: JustValue, isShadowIncludingInclusiveAncestorOf a: JustValue) -> Bool {
        shadowIncludingAncestor(root(node.bits), of: a.bits)
    }
    func retarget(_ h: JustHeapPtr, _ a: JustValue, against b: JustValue) -> JustValue {
        var x = a.bits
        while true {
            if !a.isObj || !known.contains(x) { return justDupped(JustValue(bits: x)) }
            let r = root(x)
            if !isShadowRoot(r) || shadowIncludingAncestor(r, of: b.bits) { return justDupped(JustValue(bits: x)) }
            x = shadowHost[r]!
        }
    }
    func isDefaultPassiveTarget(_ h: JustHeapPtr, _ t: JustValue) -> Bool { windows.contains(t.bits) }
}

final class EventsTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var tree: FakeEventTree!
    private var errors: [String] = []
    private var h: JustHeapPtr { rt.heap }

    override func setUp() {
        var o = JustOptions(); o.globalScope = .window
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        tree = FakeEventTree()
        justSetEventPathProvider(ctx.realm, tree)
        errors = []
        rt.onError = { [unowned self] e in self.errors.append(self.ctx.string(of: e) ?? "?") }
        let t = tree!
        ctx.defineFunction(on: ctx.global, name: "__link", length: 2) { _, _, a in
            t.parentOf[a[0].bits] = a[1].bits; t.known.insert(a[0].bits); t.known.insert(a[1].bits); return .undefined
        }
        ctx.defineFunction(on: ctx.global, name: "__shadow", length: 3) { _, _, a in
            t.shadowHost[a[0].bits] = a[1].bits; t.known.insert(a[0].bits); t.known.insert(a[1].bits)
            if a[2].isBool && a[2].boolValue { t.closed.insert(a[0].bits) }
            return .undefined
        }
        ctx.defineFunction(on: ctx.global, name: "__window", length: 1) { _, _, a in
            t.windows.insert(a[0].bits); t.known.insert(a[0].bits); return .undefined
        }
        ctx.defineFunction(on: ctx.global, name: "__currentEvent", length: 0) { c, _, _ in
            justEventCurrentEvent(c.runtime.heap)
        }
    }
    override func tearDown() {
        justEventSignalHooks = nil
        ctx = nil; rt.teardown(); rt = nil; tree = nil
    }

    @discardableResult
    private func run(_ src: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        let v = ctx.eval(source: src, filename: "t.js")
        if v.isException {
            let e = ctx.takeException(); defer { ctx.release(e) }
            return "THROW " + (ctx.string(of: e) ?? "?")
        }
        defer { ctx.release(v) }
        return ctx.string(of: v) ?? "?"
    }
    private func check(_ src: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(run(src), expected, src, file: file, line: line)
    }

    /// A > B > C, a capture and a bubble listener on each, logging "<name><phase>".
    private let treeJS = """
    var log = [];
    var A = new EventTarget(), B = new EventTarget(), C = new EventTarget();
    A.n = 'A'; B.n = 'B'; C.n = 'C';
    __link(C, B); __link(B, A);
    function L(t, cap) { t.addEventListener('x', function (e) { log.push(this.n + (cap ? 'c' : 'b') + e.eventPhase); }, cap); }
    [A, B, C].forEach(function (t) { L(t, false); L(t, true); });
    """

    // MARK: EventTarget / dispatch

    func testConstructAndBasicDispatch() {
        check("""
        var t = new EventTarget(), seen = [];
        t.addEventListener('foo', function (e) { seen.push(this === t, e.target === t, e.currentTarget === t, e.eventPhase, e.type, e.isTrusted); });
        var e = new Event('foo');
        var r = t.dispatchEvent(e);
        seen.push(r, e.eventPhase, e.currentTarget, e.target === t, e.isTrusted);
        seen.join()
        """, "true,true,true,2,foo,false,true,0,,true,false")
        check("typeof EventTarget + ' ' + (new EventTarget() instanceof EventTarget) + ' ' + Object.getPrototypeOf(Event.prototype)", "function true [object Object]")
        check("Event.length + ',' + CustomEvent.length + ',' + EventTarget.length + ',' + EventTarget.prototype.addEventListener.length", "1,1,0,2")
        check("try { Event('x') } catch (e) { e.constructor.name }", "TypeError")
        check("try { new Event() } catch (e) { e.constructor.name }", "TypeError")
    }

    func testCaptureTargetBubbleOrder() {
        check(treeJS + "C.dispatchEvent(new Event('x', {bubbles: true})); log.join()", "Ac1,Bc1,Cc2,Cb2,Bb3,Ab3")
        check(treeJS + "C.dispatchEvent(new Event('x')); log.join()", "Ac1,Bc1,Cc2,Cb2")
        // At the target, capture listeners run before bubble listeners whatever the registration order.
        check("""
        var t = new EventTarget(), o = [];
        t.addEventListener('y', function () { o.push('bub'); });
        t.addEventListener('y', function () { o.push('cap'); }, true);
        t.dispatchEvent(new Event('y')); o.join()
        """, "cap,bub")
    }

    func testStopPropagation() {
        check(treeJS + "B.addEventListener('x', function (e) { e.stopPropagation(); }, true); C.dispatchEvent(new Event('x', {bubbles: true})); log.join()", "Ac1,Bc1")
        check("""
        var t = new EventTarget(), o = [];
        t.addEventListener('z', function (e) { o.push(1); e.stopImmediatePropagation(); });
        t.addEventListener('z', function () { o.push(2); });
        var e = new Event('z'); t.dispatchEvent(e); o.push(e.cancelBubble); o.join()
        """, "1,false")
        // cancelBubble = true stops; = false does not clear it.
        check(treeJS + "B.addEventListener('x', function (e) { e.cancelBubble = true; e.cancelBubble = false; }, true); C.dispatchEvent(new Event('x', {bubbles: true})); log.join()", "Ac1,Bc1")
        // WebKit: a flag set before dispatch is cleared when it starts.
        check("var t = new EventTarget(), n = 0; t.addEventListener('q', function () { n++; }); var e = new Event('q'); e.stopPropagation(); t.dispatchEvent(e); n", "1")
    }

    func testPreventDefaultAndPassive() {
        check("""
        var t = new EventTarget(), r = [];
        t.addEventListener('a', function (e) { e.preventDefault(); r.push(e.defaultPrevented, e.returnValue); });
        r.push(t.dispatchEvent(new Event('a', {cancelable: true})));
        r.push(t.dispatchEvent(new Event('a')));
        r.join()
        """, "true,false,false,false,true,true")
        check("""
        var t = new EventTarget(), r = [];
        t.addEventListener('p', function (e) { e.preventDefault(); r.push(e.defaultPrevented); }, {passive: true});
        r.push(t.dispatchEvent(new Event('p', {cancelable: true}))); r.join()
        """, "false,true")
        check("var e = new Event('a', {cancelable: true}); e.returnValue = false; var x = e.defaultPrevented; e.returnValue = true; x + ',' + e.defaultPrevented", "true,true")
    }

    func testDefaultPassiveOnWindow() {
        check("""
        var w = new EventTarget(); __window(w);
        var r = [];
        w.addEventListener('touchstart', function (e) { e.preventDefault(); r.push(e.defaultPrevented); });
        w.addEventListener('touchstart', function (e) { e.preventDefault(); r.push(e.defaultPrevented); }, {passive: false});
        r.push(w.dispatchEvent(new Event('touchstart', {cancelable: true}))); r.join()
        """, "false,true,false")
    }

    func testOnceDuplicatesAndRemove() {
        check("""
        var t = new EventTarget(), n = 0; function f() { n++; }
        t.addEventListener('a', f, {once: true}); t.dispatchEvent(new Event('a')); t.dispatchEvent(new Event('a')); n
        """, "1")
        check("var t = new EventTarget(), n = 0; function f() { n++; } t.addEventListener('a', f); t.addEventListener('a', f); t.addEventListener('a', f, true); t.dispatchEvent(new Event('a')); n", "2")
        check("var t = new EventTarget(), n = 0; function f() { n++; } t.addEventListener('a', f, true); t.removeEventListener('a', f); t.dispatchEvent(new Event('a')); t.removeEventListener('a', f, {capture: true}); t.dispatchEvent(new Event('a')); n", "1")
        // A listener removed during dispatch does not run; one added does not run for this dispatch.
        check("""
        var t = new EventTarget(), o = [];
        function b() { o.push('b'); } function c() { o.push('c'); }
        t.addEventListener('a', function () { o.push('a'); t.removeEventListener('a', b); t.addEventListener('a', c); });
        t.addEventListener('a', b);
        t.dispatchEvent(new Event('a')); t.dispatchEvent(new Event('a')); o.join()
        """, "a,a,c")
        check("var t = new EventTarget(); t.addEventListener('a', null); t.removeEventListener('a', null); 'ok'", "ok")
    }

    func testHandleEventObjectsAndErrors() {
        check("""
        var t = new EventTarget(), o = { n: 0, handleEvent: function (e) { this.n++; o.self = this; } };
        t.addEventListener('a', o); t.dispatchEvent(new Event('a')); o.n + ',' + (o.self === o)
        """, "1,true")
        check("""
        var t = new EventTarget(), n = 0;
        t.addEventListener('a', {});
        t.addEventListener('a', function () { throw new Error('boom'); });
        t.addEventListener('a', function () { n++; });
        t.dispatchEvent(new Event('a')); n
        """, "1")
        XCTAssertEqual(errors.count, 2)
        XCTAssertTrue(errors.first?.contains("The listener object has no callable handleEvent") ?? false, "\(errors)")
        XCTAssertTrue(errors.last?.contains("boom") ?? false, "\(errors)")
    }

    func testDispatchingTwiceThrows() {
        check("""
        var t = new EventTarget(), r;
        t.addEventListener('a', function (e) { try { t.dispatchEvent(e); } catch (x) { r = x.name + ': ' + x.message; } });
        t.dispatchEvent(new Event('a')); r
        """, "InvalidStateError: Failed to execute 'dispatchEvent' on 'EventTarget': The event is already being dispatched.")
        check("try { new EventTarget().dispatchEvent({}) } catch (e) { e.constructor.name }", "TypeError")
        check("var e = new Event('a'); new EventTarget().dispatchEvent(e); new EventTarget().dispatchEvent(e)", "true")
    }

    func testInitEventIgnoredWhileDispatching() {
        check("""
        var t = new EventTarget(), r = [];
        t.addEventListener('a', function (e) { e.initEvent('b', true, true); r.push(e.type, e.bubbles); });
        var e = new Event('a'); t.dispatchEvent(e); e.initEvent('c', true, false); r.push(e.type, e.bubbles, e.cancelable); r.join()
        """, "a,false,c,true,false")
    }

    func testCurrentEventDuringListener() {
        check("""
        var t = new EventTarget(), r = [];
        var e = new Event('a');
        t.addEventListener('a', function (ev) { r.push(__currentEvent() === ev); });
        t.dispatchEvent(e); r.push(__currentEvent() === undefined); r.join()
        """, "true,true")
    }

    // MARK: composedPath / shadow trees

    private let shadowJS = """
    var doc = new EventTarget(), host = new EventTarget(), sr = new EventTarget(), inner = new EventTarget();
    doc.n = 'doc'; host.n = 'host'; sr.n = 'sr'; inner.n = 'inner';
    __link(host, doc); __link(inner, sr);
    function names(a) { return a.map(function (x) { return x.n; }).join('>'); }
    var out = [];
    function watch(t) { t.addEventListener('e', function (ev) { out.push(this.n + ':' + ev.target.n + ':' + names(ev.composedPath())); }); }
    [doc, host, sr, inner].forEach(watch);
    """

    func testComposedPathOpenShadow() {
        check(shadowJS + "__shadow(sr, host, false); inner.dispatchEvent(new Event('e', {bubbles: true, composed: true})); out.join(' | ')",
              "inner:inner:inner>sr>host>doc | sr:inner:inner>sr>host>doc | host:host:inner>sr>host>doc | doc:host:inner>sr>host>doc")
        check(shadowJS + "__shadow(sr, host, false); inner.dispatchEvent(new Event('e', {bubbles: true})); out.join(' | ')",
              "inner:inner:inner>sr | sr:inner:inner>sr")
    }

    func testComposedPathClosedShadow() {
        check(shadowJS + "__shadow(sr, host, true); inner.dispatchEvent(new Event('e', {bubbles: true, composed: true})); out.join(' | ')",
              "inner:inner:inner>sr>host>doc | sr:inner:inner>sr>host>doc | host:host:host>doc | doc:host:host>doc")
        check(shadowJS + "__shadow(sr, host, true); var ev = new Event('e', {bubbles: true, composed: true}); inner.dispatchEvent(ev); ev.composedPath().length + ',' + ev.target.n",
              "0,host")
    }

    // MARK: CustomEvent / Event members

    func testCustomEventAndMembers() {
        check("var e = new CustomEvent('c', {detail: {a: 1}}); e.detail.a + ',' + (e instanceof Event) + ',' + new CustomEvent('c').detail", "1,true,null")
        check("var e = new CustomEvent('c'); e.initCustomEvent('d', true, false, 5); e.type + e.bubbles + e.detail", "dtrue5")
        check("var e = new Event('x', {bubbles: 1, cancelable: 0, composed: 'y'}); [e.bubbles, e.cancelable, e.composed, e.eventPhase, e.target, e.srcElement, e.defaultPrevented, e.returnValue].join()",
              "true,false,true,0,,,false,true")
        check("[Event.NONE, Event.CAPTURING_PHASE, Event.AT_TARGET, Event.BUBBLING_PHASE].join()", "0,1,2,3")
        check("var e = new Event('x'); typeof e.timeStamp + ',' + (e.timeStamp >= 0) + ',' + Object.getOwnPropertyNames(e).join()", "number,true,isTrusted")
        check("var e = new Event('x'); e.composedPath().length", "0")
        check("Object.prototype.toString.call(new MouseEvent('click'))", "[object MouseEvent]")
    }

    // MARK: UI events

    func testMouseEvent() {
        check("var m = new MouseEvent('click', {clientX: 10.7, clientY: -3.2, screenX: NaN, button: 2, ctrlKey: true, buttons: 3}); [m.clientX, m.clientY, m.screenX, m.x, m.button, m.buttons, m.which, m.ctrlKey, m.getModifierState('Control'), m.getModifierState('Fn'), m.detail, m.view, m.relatedTarget].join()",
              "10,-4,0,10,2,3,3,true,true,false,0,,")
        check("var m = new MouseEvent('click'); m.which + ',' + m.pageX + ',' + m.offsetX + ',' + (m instanceof UIEvent)", "1,0,0,true")
        check("var m = new MouseEvent('x'); m.initMouseEvent('y', true, true, null, 2, 1, 2, 3, 4, false, true, false, false, 1, null); [m.type, m.bubbles, m.detail, m.screenX, m.clientY, m.altKey, m.button].join()",
              "y,true,2,1,4,true,1")
        check("new UIEvent('u', {detail: 4}).detail + ',' + new UIEvent('u').which", "4,0")
    }

    func testPointerEvent() {
        check("var p = new PointerEvent('pointerdown', {pointerId: 7, pointerType: 'pen', isPrimary: true, pressure: 0.5}); [p.pointerId, p.pointerType, p.isPrimary, p.pressure, p.width, p.height, p.tiltX, p.altitudeAngle === Math.PI / 2, p.azimuthAngle].join()",
              "7,pen,true,0.5,1,1,0,true,0")
        check("var p = new PointerEvent('x', {tiltX: 0, tiltY: 45}); (Math.abs(p.altitudeAngle - Math.PI / 4) < 1e-9) + ',' + (Math.abs(p.azimuthAngle - Math.PI / 2) < 1e-9)", "true,true")
        check("var p = new PointerEvent('x', {altitudeAngle: Math.PI / 4, azimuthAngle: 0}); p.tiltX + ',' + p.tiltY", "45,0")
        check("new PointerEvent('x').pointerType + '|' + new PointerEvent('x').getCoalescedEvents().length", "|0")
    }

    func testKeyboardWheelFocusInputComposition() {
        check("var k = new KeyboardEvent('keydown', {key: 'a', code: 'KeyA', keyCode: 65, shiftKey: true, repeat: true, which: 65}); [k.key, k.code, k.keyCode, k.shiftKey, k.repeat, k.which, k.location, k.getModifierState('Shift'), KeyboardEvent.DOM_KEY_LOCATION_NUMPAD].join()",
              "a,KeyA,65,true,true,65,0,true,3")
        check("var k = new KeyboardEvent('x'); k.key + '|' + k.code + '|' + k.charCode", "||0")
        check("var w = new WheelEvent('wheel', {deltaY: 120.6, deltaX: -3}); [w.deltaY, w.deltaMode, w.wheelDeltaY, w.wheelDeltaX, w.wheelDelta, WheelEvent.DOM_DELTA_PAGE].join()",
              "120.6,0,-120,3,-120,2")
        check("var w = new WheelEvent('wheel', {deltaX: 5}); w.wheelDelta", "-5")
        check("var t = new EventTarget(); var f = new FocusEvent('focus', {relatedTarget: t}); (f.relatedTarget === t) + ',' + new FocusEvent('blur').relatedTarget", "true,null")
        check("var i = new InputEvent('input', {data: 'x', inputType: 'insertText'}); i.data + ',' + i.inputType + ',' + new InputEvent('i').data + ',' + i.getTargetRanges().length", "x,insertText,null,0")
        check("var c = new CompositionEvent('compositionstart', {data: 'あ'}); c.data + ',' + new CompositionEvent('x').data.length", "あ,0")
    }

    func testTouch() {
        check("""
        var t = new EventTarget();
        var a = new Touch({identifier: 1, target: t, clientX: 5, clientY: 6});
        var e = new TouchEvent('touchstart', {touches: [a], changedTouches: [a], ctrlKey: true});
        [e.touches.length, e.touches[0] === a, e.touches.item(0).clientX, e.targetTouches.length, e.changedTouches.item(5), e.ctrlKey, a.target === t, a.identifier].join()
        """, "1,true,5,0,,true,true,1")
        check("try { new Touch({identifier: 1}) } catch (e) { e.constructor.name }", "TypeError")
        check("new TouchEvent('x').touches.length", "0")
    }

    // MARK: Event handler attributes (Swift helper)

    private func targetImpl(_ name: String) -> JustEventTargetImpl {
        let v = ctx.get(ctx.global, name); defer { ctx.release(v) }
        return justEventTargetImpl(h, v.objPtr)!
    }
    private func setHandler(_ target: String, _ type: String, _ js: String, kind: JustEventHandlerKind = .normal) {
        let f = ctx.eval(source: "(\(js))", filename: "t.js")
        justEventHandlerSet(h, targetImpl(target), type, f, kind: kind)
        ctx.release(f)
    }

    func testHandlerOrdering() {
        run("var T = new EventTarget(), o = []; T.addEventListener('a', function () { o.push('L1'); });")
        setHandler("T", "a", "function () { o.push('H1'); }")
        run("T.addEventListener('a', function () { o.push('L2'); });")
        setHandler("T", "a", "function () { o.push('H2'); }")       // replaced in place
        check("T.dispatchEvent(new Event('a')); o.join()", "L1,H2,L2")
        justEventHandlerSet(h, targetImpl("T"), "a", .null)
        setHandler("T", "a", "function () { o.push('H3'); }")       // re-added at the end
        check("o = []; T.dispatchEvent(new Event('a')); o.join()", "L1,L2,H3")
        let g = justEventHandlerGet(h, targetImpl("T"), "a")
        XCTAssertTrue(g.isObj); justFree(h, g)
        XCTAssertTrue(justEventHandlerGet(h, targetImpl("T"), "b").isNull)
    }

    func testHandlerReturnValues() {
        run("var T = new EventTarget(), self;")
        setHandler("T", "a", "function (e) { self = this; return false; }")
        check("var e = new Event('a', {cancelable: true}); [T.dispatchEvent(e), self === T].join()", "false,true")
        setHandler("T", "b", "function (e) { return true; }")
        check("T.dispatchEvent(new Event('b', {cancelable: true}))", "true")
        setHandler("T", "beforeunload", "function (e) { return 'x'; }", kind: .onBeforeUnload)
        check("T.dispatchEvent(new Event('beforeunload', {cancelable: true}))", "false")
        setHandler("T", "c", "function (e) { return 0; }")
        check("T.dispatchEvent(new Event('c', {cancelable: true}))", "true")
    }

    func testContentAttributeHandler() {
        run("var T = new EventTarget(); var got;")
        justEventHandlerSetSource(h, targetImpl("T"), "a", "got = event.type + (this === T);")
        check("T.dispatchEvent(new Event('a')); got", "atrue")
        justEventHandlerSetSource(h, targetImpl("T"), "b", "return (")
        check("T.dispatchEvent(new Event('b'))", "true")
        XCTAssertEqual(errors.count, 1, "\(errors)")
    }

    // MARK: Host events

    func testHostEventsAreTrusted() {
        run("var T = new EventTarget(), r = []; T.addEventListener('pointerdown', function (e) { r.push(e.isTrusted, e.constructor.name, e.clientX, e.pointerType); e.preventDefault(); });")
        var s = JustHostEvent(.pointer, "pointerdown", bubbles: true, cancelable: true)
        s.clientX = 12; s.pointerType = "touch"
        let t = ctx.get(ctx.global, "T"); defer { ctx.release(t) }
        XCTAssertEqual(justDispatchHostEvent(h, target: t, s), false)
        check("r.join()", "true,PointerEvent,12,touch")
        // Legacy prefixed types apply to trusted events only.
        run("var n = 0; T.addEventListener('webkitAnimationEnd', function () { n++; });")
        _ = justDispatchHostEvent(h, target: t, JustHostEvent(.event, "animationend"))
        check("T.dispatchEvent(new Event('animationend')); n", "1")
        var k = JustHostEvent(.keyboard, "keydown"); k.key = "Enter"; k.keyCode = 13
        run("var kk; T.addEventListener('keydown', function (e) { kk = e.key + e.which + e.isTrusted; });")
        _ = justDispatchHostEvent(h, target: t, k)
        check("kk", "Enter13true")
        var tc = JustHostEvent(.touch, "touchstart")
        tc.touches = [JustHostTouch(identifier: 3, target: t, clientX: 1, clientY: 2)]
        run("var tt; T.addEventListener('touchstart', function (e) { tt = e.touches.length + ':' + e.touches[0].identifier + ':' + (e.touches[0].target === T); });")
        _ = justDispatchHostEvent(h, target: t, tc)
        check("tt", "1:3:true")
    }

    func testFireSimpleEventSeam() {
        run("var T = new EventTarget(), r; T.addEventListener('load', function (e) { r = e.isTrusted + ',' + e.bubbles + ',' + e.cancelable; });")
        justFireSimpleEvent(h, targetImpl("T"), "load")
        check("r", "true,false,false")
    }

    // MARK: Signal hooks (AbortSignal is BRG-07's)

    func testSignalHooks() {
        // BRG-07 is merged: the hooks are the real AbortSignal ones (installed with the web surface).
        XCTAssertNotNil(justEventSignalHooks)
        run("var T = new EventTarget(), C1 = new AbortController(), C2 = new AbortController(), n = 0; function f() { n++; } function g() { n += 10; } C2.abort();")
        run("T.addEventListener('a', f, {signal: C1.signal}); T.addEventListener('a', g, {signal: C2.signal});")
        check("T.dispatchEvent(new Event('a')); n", "1")
        run("C1.abort()")
        check("T.dispatchEvent(new Event('a')); n", "1")
    }

    // MARK: Retention / leaks

    /// Materializes every interface object / prototype the leak tests touch (they stay for the realm's life).
    private func warm() {
        run("[EventTarget, Event, CustomEvent, MouseEvent, PointerEvent, TouchEvent, Touch, TouchList, UIEvent].forEach(function (c) { Object.getOwnPropertyNames(c.prototype); }); new EventTarget().dispatchEvent(new Event('w')); 0")
        rt.collectGarbage()
    }

    func testListenersAreReleased() {
        warm()
        let before = rt.stats.liveObjects
        run("""
        (function () {
          for (var i = 0; i < 50; i++) {
            var t = new EventTarget();
            t.addEventListener('a', function () { return t; });          // cycle: target -> listener -> target
            t.self = t;
            var o = { handleEvent: function () {} }; o.t = t; t.addEventListener('b', o, {once: true});
            t.dispatchEvent(new CustomEvent('b', {detail: t}));
            t.dispatchEvent(new MouseEvent('a', {relatedTarget: t}));
          }
          var p = new PointerEvent('x', {coalescedEvents: [new PointerEvent('y')]});
          var te = new TouchEvent('t', {touches: [new Touch({identifier: 1, target: new EventTarget()})]});
        })(); 0
        """)
        rt.collectGarbage()
        XCTAssertEqual(rt.stats.liveObjects, before)
    }

    func testHandlersAreReleased() {
        warm()
        run("var T = null;")
        let before = rt.stats.liveObjects
        run("T = new EventTarget();")
        setHandler("T", "a", "function () { return T; }")
        justEventHandlerSetSource(h, targetImpl("T"), "b", "1")
        check("T.dispatchEvent(new Event('b'))", "true")
        run("T = null;")
        rt.collectGarbage()
        XCTAssertEqual(rt.stats.liveObjects, before)
    }

    func testDispatchHoldsEventAndTargetsOnlyWhileRunning() {
        warm()
        let before = rt.stats.liveObjects
        run("(function () {" + treeJS + "for (var i = 0; i < 20; i++) C.dispatchEvent(new Event('x', {bubbles: true})); })(); 0")
        rt.collectGarbage()
        XCTAssertEqual(rt.stats.liveObjects, before)
    }
}
