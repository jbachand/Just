// WindowNamedPropertiesTests — named access on the Window object (Page/WindowNamedProperties.swift): ids and
// embed / form / img / object names as window properties through the WindowProperties object, shadowing by real
// properties and globals, several matches as a live HTMLCollection, and the prototype chain WebKit shows.

import XCTest
@testable import Just

final class WindowNamedPropertiesTests: XCTestCase {
    private func check(_ page: PageHarness, _ source: String, file: StaticString = #filePath, line: UInt = #line) {
        let result = page.check(source)
        XCTAssertTrue(result.ok, result.detail, file: file, line: line)
    }

    func testPrototypeChain() {
        let page = PageHarness()
        check(page, """
            var wp = Object.getPrototypeOf(Window.prototype);
            Object.prototype.toString.call(wp) === '[object WindowProperties]'
                && Object.getPrototypeOf(wp) === EventTarget.prototype
                && !('WindowProperties' in window)
            """)
    }

    func testIdsAndNamesResolve() {
        let page = PageHarness()
        check(page, """
            const bad = [], t = (label, v) => { if (!v) bad.push(label); };
            var d = document.createElement('div'); d.setAttribute('id', 'zz'); document.body.appendChild(d);
            t('window.zz', window.zz === d); t('bare', zz === d); t('typeof', typeof zz === 'object'); t('in', 'zz' in window);
            var desc = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(Window.prototype), 'zz');
            t('desc', desc && desc.value === d && desc.writable && desc.configurable && !desc.enumerable);
            t('keys', !Object.keys(window).includes('zz') && !Object.prototype.hasOwnProperty.call(window, 'zz'));
            var f = document.createElement('form'); f.setAttribute('name', 'signup'); document.body.appendChild(f);
            t('form', window.signup === f);
            var s = document.createElement('span'); s.setAttribute('name', 'notnamed'); document.body.appendChild(s);
            t('span', window.notnamed === undefined);
            d.remove();
            t('removed', window.zz === undefined && !('zz' in window));
            var threw = false; try { zz; } catch (e) { threw = e instanceof ReferenceError; }
            t('reference', threw);
            bad.length === 0 || bad.join()
            """)
    }

    func testSeveralMatchesAreACollection() {
        let page = PageHarness()
        check(page, """
            var a = document.createElement('img'); a.setAttribute('name', 'pic'); document.body.appendChild(a);
            var b = document.createElement('p'); b.setAttribute('id', 'pic'); document.body.appendChild(b);
            var c = window.pic;
            var ok = c instanceof HTMLCollection && c.length === 2 && c[0] === a && c[1] === b;
            var e = document.createElement('div'); e.setAttribute('id', 'pic'); document.body.appendChild(e);
            ok && c.length === 3 && c[2] === e
            """)
    }

    func testRealPropertiesAndGlobalsShadow() {
        let page = PageHarness()
        check(page, """
            for (const id of ['location', 'navigator', 'mine', 'Array']) {
                var el = document.createElement('div'); el.setAttribute('id', id); document.body.appendChild(el);
            }
            var mine = 5;
            var ok = window.location !== undefined && !(window.location instanceof HTMLElement);
            ok &&= navigator.userAgent !== undefined && mine === 5 && window.mine === 5 && Array.isArray([]);
            var x = document.createElement('div'); x.setAttribute('id', 'later'); document.body.appendChild(x);
            window.later = 7;
            ok &&= window.later === 7 && Object.prototype.hasOwnProperty.call(window, 'later');
            delete window.later;
            ok && window.later === x
            """)
    }

    func testOwnPropertyNames() {
        let page = PageHarness()
        check(page, """
            var a = document.createElement('div'); a.setAttribute('id', 'one'); document.body.appendChild(a);
            var b = document.createElement('embed'); b.setAttribute('name', 'two'); document.body.appendChild(b);
            var names = Object.getOwnPropertyNames(Object.getPrototypeOf(Window.prototype));
            names.includes('one') && names.includes('two') && names.indexOf('one') < names.indexOf('two')
            """)
    }
}
