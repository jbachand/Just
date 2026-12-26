// MoreEventsTests — MORE-EVENTS (DOM/MoreEvents.swift, Overlay/dom-more-events.idl): PopStateEvent, HashChangeEvent,
// ClipboardEvent, DragEvent, ToggleEvent, SecurityPolicyViolationEvent, DeviceMotionEvent, DeviceOrientationEvent and
// the <details> ToggleEvent. Expected values are WKWebView's.

import XCTest
@testable import Just

final class MoreEventsTests: XCTestCase {
    func testConstructorsAndMembers() {
        let page = PageHarness()
        let r = page.check("""
            const chain = o => { const a = []; for (let p = Object.getPrototypeOf(o); p && a.length < 4; p = Object.getPrototypeOf(p)) a.push(p.constructor.name); return a.join('>'); };
            const p = new PopStateEvent('popstate', {state: {a: 1}}), hc = new HashChangeEvent('hashchange', {oldURL: 'a', newURL: 'b'});
            const c = new ClipboardEvent('copy', {bubbles: true}), d = new DragEvent('drop', {clientX: 3});
            const t = new ToggleEvent('toggle', {oldState: 'closed', newState: 'open'});
            const v = new SecurityPolicyViolationEvent('securitypolicyviolation', {violatedDirective: 'x'});
            let ctor; try { new DeviceMotionEvent('devicemotion'); ctor = 'no throw'; } catch (e) { ctor = e.message; }
            const lens = [PopStateEvent, HashChangeEvent, ClipboardEvent, DragEvent, ToggleEvent, SecurityPolicyViolationEvent].map(f => f.length).join('');
            let noArgs; try { new PopStateEvent(); noArgs = 'no throw'; } catch (e) { noArgs = e.constructor.name; }
            const got = [String(p), p.state.a, p.hasUAVisualTransition, String(hc), hc.oldURL, hc.newURL, c.clipboardData, c.bubbles,
                String(d), d.dataTransfer, d.clientX, chain(d), t.oldState, t.newState, t.source, v.violatedDirective, v.blockedURI,
                v.disposition, v.statusCode, ctor, lens, noArgs, typeof DeviceMotionEvent.requestPermission,
                typeof DeviceOrientationEvent.requestPermission, String(document.createEvent('DragEvent')),
                String(document.createEvent('DeviceMotionEvent')), String(document.createEvent('DeviceOrientationEvent'))];
            JSON.stringify(got) === JSON.stringify(['[object PopStateEvent]', 1, false, '[object HashChangeEvent]', 'a', 'b', null, true,
                '[object DragEvent]', null, 3, 'DragEvent>MouseEvent>UIEvent>Event', 'closed', 'open', null, 'x', '', 'enforce', 0,
                'Illegal constructor', '111111', 'TypeError', 'function', 'function', '[object DragEvent]',
                '[object DeviceMotionEvent]', '[object DeviceOrientationEvent]']) || JSON.stringify(got)
            """)
        XCTAssertTrue(r.ok, r.detail)
    }

    func testDeviceEventsInitAndPermission() {
        let page = PageHarness(timers: true)
        page.run("""
            globalThis.out = {};
            const m = document.createEvent('DeviceMotionEvent');
            m.initDeviceMotionEvent('devicemotion', true, false, {x: 1}, null, null, 16);
            const o = document.createEvent('DeviceOrientationEvent');
            o.initDeviceOrientationEvent('deviceorientation', false, false, 1, 2, null);
            out.init = [m.type, m.bubbles, m.acceleration.x, m.accelerationIncludingGravity, m.interval, o.alpha, o.beta, o.gamma, o.webkitCompassHeading].join();
            DeviceMotionEvent.requestPermission().then(r => out.motion = 'res ' + r, e => out.motion = e.name + ': ' + e.message);
            DeviceOrientationEvent.requestPermission().then(r => out.orient = 'res ' + r, e => out.orient = e.name + ': ' + e.message);
            """)
        page.settle()
        let r = page.check("""
            JSON.stringify([out.init, out.motion, out.orient]) === JSON.stringify(['devicemotion,true,1,,16,1,2,,',
                'NotAllowedError: Requesting device motion access requires a user gesture to prompt',
                'NotAllowedError: Requesting device orientation access requires a user gesture to prompt']) || JSON.stringify(out)
            """)
        XCTAssertTrue(r.ok, r.detail)
    }

    func testDetailsToggleIsToggleEvent() {
        let page = PageHarness(timers: true)
        page.run("""
            globalThis.out = [];
            const d = document.createElement('details'); document.body.appendChild(d);
            d.addEventListener('toggle', e => out.push(String(e), e.oldState, e.newState, e.isTrusted, e.bubbles));
            d.open = true;
            """)
        page.settle()
        let r = page.check("out.join() === '[object ToggleEvent],closed,open,true,false' || out.join()")
        XCTAssertTrue(r.ok, r.detail)
    }
}
