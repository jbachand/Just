// BuiltinsWebAPIGaps.swift: TEST-04. Port of JeffJSTestRunner.swift groups (WebAPIGaps 3222 = group, JeffJS line).
// Expected values are JeffJS's, unchanged; cases Just fails today are listed in BuiltinsKnownFailures.swift.

import Foundation
@testable import Just

final class JustBuiltinsWebAPIGapsGroups: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] {
        [
            ("WebAPIGaps", { $0.runBuiltinsGroup("WebAPIGaps") { $0.testWebAPIGaps() } })
        ]
    }
}

extension JustTestRunner {
    /// Small spec gaps that browser-targeted code trips over.
    mutating func testWebAPIGaps() {
        // The shared test context has no web surface (JustOptions.globalScope = .none): URL needs a window realm.
        let ctx = makeWebCtx()

        // An own property whose value is `undefined` is still an own property.
        evalCheckBool(ctx, "({z: undefined}).hasOwnProperty('z')", expect: true)
        evalCheckBool(ctx, "Object.hasOwn({z: undefined}, 'z')", expect: true)
        evalCheckBool(ctx, "'z' in {z: undefined}", expect: true)
        evalCheckBool(ctx, "({z: undefined}).hasOwnProperty('nope')", expect: false)
        evalCheckBool(ctx, """
            var d = Object.getOwnPropertyDescriptor({z: undefined}, 'z');
            d !== undefined && ('value' in d) && d.value === undefined && d.writable === true
            """, expect: true)
        evalCheckBool(ctx, """
            var d = Reflect.getOwnPropertyDescriptor({z: undefined}, 'z');
            d !== undefined && ('value' in d) && d.value === undefined
            """, expect: true)
        evalCheckBool(ctx, "Object.getOwnPropertyDescriptor({z: undefined}, 'nope') === undefined",
                      expect: true)

        // ToBoolean(symbol) is true — only the seven falsy values are false.
        evalCheck(ctx, "Symbol.iterator ? 1 : 0", expectInt: 1)
        evalCheckBool(ctx, "!!Symbol()", expect: true)
        evalCheckBool(ctx, "!Symbol.iterator", expect: false)
        evalCheckBool(ctx, "(function(){ var s = Symbol('x'); if (s) { return true; } return false; })()",
                      expect: true)

        // A class's `prototype` is non-writable, non-enumerable and
        // non-configurable; an ordinary function's is writable only.
        evalCheckBool(ctx, """
            var d = Object.getOwnPropertyDescriptor(class {}, 'prototype');
            d.writable === false && d.enumerable === false && d.configurable === false
            """, expect: true)
        evalCheckBool(ctx, """
            class K {}
            var d = Object.getOwnPropertyDescriptor(K.prototype, 'constructor');
            d.writable === true && d.enumerable === false && d.configurable === true
            """, expect: true)
        evalCheckBool(ctx, """
            var d = Object.getOwnPropertyDescriptor(function(){}, 'prototype');
            d !== undefined && d.writable === true && d.enumerable === false && d.configurable === false
            """, expect: true)
        evalCheckBool(ctx, "(function(){}).hasOwnProperty('prototype')", expect: true)
        // Sloppy-mode writes to a non-writable property are a silent no-op,
        // not an error.
        evalCheckBool(ctx, """
            class L {}
            var before = L.prototype;
            L.prototype = 5;
            L.prototype === before
            """, expect: true)
        evalCheckBool(ctx, "var fr = Object.freeze({a:1}); fr.a = 2; fr.a === 1", expect: true)

        // URLSearchParams: parsing, the full method set, and a live
        // url.searchParams.
        evalCheckStr(ctx, """
            var p = new URLSearchParams("a=1&a=2&b=%20x&c=d+e");
            [p.get("a"), p.getAll("a").join(","), p.get("b"), p.get("c"),
             String(p.get("zz")), String(p.has("a")), String(p.has("zz")), String(p.size)].join("|")
            """, expect: "1|1,2| x|d e|null|true|false|4")
        evalCheckStr(ctx, """
            var p = new URLSearchParams("a=1");
            p.append("a", "2"); p.append("b", "x y");
            var s1 = p.toString();
            p.set("a", "9");
            var s2 = p.toString();
            p.delete("b");
            [s1, s2, p.toString(), String(p.size)].join("|")
            """, expect: "a=1&a=2&b=x+y|a=9&b=x+y|a=9|1")
        evalCheckStr(ctx, "new URLSearchParams({x: '1', y: 'two words'}).toString()",
                     expect: "x=1&y=two+words")
        evalCheckStr(ctx, "new URLSearchParams([['k','v'],['k2','v2']]).toString()",
                     expect: "k=v&k2=v2")
        evalCheckStr(ctx, "new URLSearchParams(new Map([['a','1'],['b','2']])).toString()",
                     expect: "a=1&b=2")
        evalCheckStr(ctx, """
            var src = new URLSearchParams("a=1");
            var copy = new URLSearchParams(src);
            copy.append("b", "2");
            src.toString() + "|" + copy.toString()
            """, expect: "a=1|a=1&b=2")
        evalCheckStr(ctx, "var s = new URLSearchParams('c=3&a=1&b=2'); s.sort(); s.toString()",
                     expect: "a=1&b=2&c=3")
        evalCheckStr(ctx, """
            var p = new URLSearchParams("x=1&y=2");
            var acc = [];
            p.forEach(function(v, k){ acc.push(k + "=" + v); });
            var it = [];
            for (var e of p) { it.push(e[0] + ":" + e[1]); }
            [[...p.keys()].join(","), [...p.values()].join(","), acc.join("&"), it.join(",")].join("|")
            """, expect: "x,y|1,2|x=1&y=2|x:1,y:2")
        evalCheckBool(ctx, "typeof new URLSearchParams('a=1')[Symbol.iterator] === 'function'",
                      expect: true)
        evalCheckStr(ctx, """
            var u = new URL("https://ex.com/p?a=1#frag");
            var before = u.search + " " + u.href;
            u.searchParams.append("b", "2 3");
            var after = u.search + " " + u.href;
            u.searchParams.delete("a"); u.searchParams.delete("b");
            [before, after, u.search + "|" + u.href].join(" / ")
            """, expect: "?a=1 https://ex.com/p?a=1#frag / ?a=1&b=2+3 https://ex.com/p?a=1&b=2+3#frag / |https://ex.com/p#frag")
        // The query is kept as parsed (WHATWG URL): a key without `=` does not
        // gain one until searchParams is mutated (URLSearchParams update steps).
        evalCheckStr(ctx, """
            var base = "https://ex.com/dir/page";
            var a = new URL("/a?x", base);
            var b = new URL("https://ex.com/p?", base);
            var c = new URL("https://ex.com/p?a=%7E&b#h");
            var r = [a.href, a.search, b.href, "[" + b.search + "]", c.href, c.search];
            a.searchParams.append("y", "1");
            r.push(a.href);
            c.search = "?q";
            r.push(c.href);
            c.search = "";
            r.push(c.href);
            r.join(" ")
            """, expect: "https://ex.com/a?x ?x https://ex.com/p? [] https://ex.com/p?a=%7E&b#h ?a=%7E&b "
                       + "https://ex.com/a?x=&y=1 https://ex.com/p?q#h https://ex.com/p#h")
        evalCheckStr(ctx, """
            var u = new URL("https://ex.com/p");
            u.search = "?z=9";
            u.searchParams.get("z") + "|" + u.search + "|" + u.href
            """, expect: "9|?z=9|https://ex.com/p?z=9")
        // The internal slot is `__uspEntries`, not the host app's `_entries`
        // FormData name.
        evalCheckBool(ctx, """
            var p = new URLSearchParams("a=1");
            p._entries === undefined && Array.isArray(p.__uspEntries)
            """, expect: true)

        // __lookupGetter__/__lookupSetter__ walk the prototype chain.
        evalCheckBool(ctx, """
            var base = { get gg(){ return 1; } };
            var child = Object.create(base);
            typeof child.__lookupGetter__('gg') === 'function' &&
              child.__lookupGetter__('nope') === undefined &&
              child.__lookupSetter__('gg') === undefined
            """, expect: true)
        evalCheck(ctx, """
            var b2 = { get v(){ return 7; } };
            var c2 = Object.create(Object.create(b2));
            var n = 0;
            for (var i = 0; i < 50; i++) { if (c2.__lookupGetter__('v')) n++; }
            n
            """, expectInt: 50)
    }
}
