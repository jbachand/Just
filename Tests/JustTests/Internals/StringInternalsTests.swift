// StringInternalsTests.swift — TEST-10: the intent of JeffJS's StringPoolTests / StringCodeUnitPointerTests at the
// JS level on Just (StringTests covers the cell API: creators, widths, ropes, the in-place append rules). A string
// some holder still references is never changed under it (in-place appends, flattening, recycled cells); results
// never depend on whether a cell was reused; hashes and atoms stay right after the accumulator moves on.

import XCTest
@testable import Just

final class StringInternalsTests: JustInternalsCase {

    func testHoldersNeverSeeTheAccumulatorMove() {
        expectTrue([
            ("array / object / Map key / Set / closure / bound arg keep their snapshot", """
                (function () {
                    var s = 'a', arr = [], obj = {}, m = new Map(), set = new Set(), fns = [];
                    for (var i = 0; i < 50; i++) {
                        s += 'b'; arr.push(s); obj['k' + i] = s; m.set(s, i); set.add(s);
                        (function (snap) { fns.push(function () { return snap }) })(s);
                    }
                    s += 'TAIL';
                    var ok = true;
                    for (var i = 0; i < 50; i++) {
                        var want = 'a' + 'b'.repeat(i + 1);
                        ok = ok && arr[i] === want && obj['k' + i] === want && m.get(want) === i && set.has(want) && fns[i]() === want
                    }
                    return ok && m.size === 50 && !m.has(s) && s.length === 55
                })()
                """),
            ("property key made from an accumulator stays findable after the accumulator grows", """
                (function () {
                    var k = 'key', o = {}; for (var i = 0; i < 20; i++) { k += i; o[k] = i }
                    var k2 = 'key', ok = true; for (var i = 0; i < 20; i++) { k2 += i; ok = ok && o[k2] === i && (k2 in o) }
                    return ok && Object.keys(o).length === 20
                })()
                """),
            ("substring / slice / charAt of an accumulator, then append", """
                (function () {
                    var s = 'x'.repeat(10), a = s.slice(2, 5), b = s.substring(0, 1), c = s[3];
                    for (var i = 0; i < 100; i++) s += 'y';
                    return a === 'xxx' && b === 'x' && c === 'x' && s.length === 110
                })()
                """),
            ("wide characters appended to a Latin-1 accumulator held elsewhere", """
                (function () {
                    var s = 'abc', held = s; s += '\\u00e9'; var h2 = s; s += '\\u4e2d'; var h3 = s; s += '\\ud83d\\ude00';
                    return held === 'abc' && h2 === 'abc\\u00e9' && h3.length === 5 && s.length === 7 && s.codePointAt(5) === 0x1f600
                })()
                """),
            ("rope flattened by one holder reads the same through another", """
                (function () {
                    var parts = []; for (var i = 0; i < 200; i++) parts.push('p' + i);
                    var r = ''; for (var i = 0; i < 200; i++) r = r + parts[i];
                    var other = r; var flat = r.charCodeAt(5) + r.indexOf('p199');
                    return other === r && other.length === r.length && flat > 0 && other.endsWith('p199')
                })()
                """),
        ])
    }

    /// Short-string churn: results are the same as without any reuse (compare against a fixed checksum).
    func testShortStringChurnIsDeterministic() {
        let src = """
            (function () {
                var h = 0, m = new Map();
                for (var i = 0; i < 20000; i++) {
                    var s = 'k' + (i % 97), t = s + '_' + (i & 7), u = t.toUpperCase();
                    m.set(t, (m.get(t) || 0) + 1);
                    for (var j = 0; j < u.length; j++) h = (h * 31 + u.charCodeAt(j)) | 0;
                    if (i % 1000 === 0) m.delete('k0_0');
                }
                return h + ':' + m.size
            })()
            """
        let a = run(src), b = run(src)
        XCTAssertFalse(a.hasPrefix("!"), a)
        XCTAssertEqual(a, b)
        XCTAssertTrue(a.hasSuffix(":776"), a)
    }

    /// Strings made in a loop and dropped give their bytes back (cells, ropes, builders, atoms of computed keys).
    func testStringChurnIsFlat() {
        assertFlat("concat / ropes / builders / computed keys", setup: """
            function step(i) {
                var s = ''; for (var k = 0; k < 20; k++) s += String.fromCharCode(97 + k) + i;
                var r = s + s; r = r + r; var parts = r.split('a');
                var o = {}; o['dyn' + i] = 1; delete o['dyn' + i];
                var w = '\\u4e2d' + i + s; return parts.length + w.length + JSON.stringify(s).length
            }
            """)
    }
}
