// BuiltinsRegExp.swift: TEST-04. Port of JeffJSTestRunner.swift groups (RegExp 2463, RegExpAlternation 11756, RegExpBacktrack 11861, RegExpCaseFolding 11975, RegExpAnnexBLookbehind 12057 = group, JeffJS line).
// Expected values are JeffJS's, unchanged; cases Just fails today are listed in BuiltinsKnownFailures.swift.

import Foundation
@testable import Just

final class JustBuiltinsRegExpGroups: JustGroupRegistration {
    override class func groups() -> [JustTestGroup] {
        [
            ("RegExp", { $0.runBuiltinsGroup("RegExp") { $0.testRegExp() } }),
            ("RegExpAlternation", { $0.runBuiltinsGroup("RegExpAlternation") { $0.testRegExpAlternation() } }),
            ("RegExpBacktrack", { $0.runBuiltinsGroup("RegExpBacktrack") { $0.testRegExpBacktrack() } }),
            ("RegExpCaseFolding", { $0.runBuiltinsGroup("RegExpCaseFolding") { $0.testRegExpCaseFolding() } }),
            ("RegExpAnnexBLookbehind", { $0.runBuiltinsGroup("RegExpAnnexBLookbehind") { $0.testRegExpAnnexBLookbehind() } })
        ]
    }
}

extension JustTestRunner {
    mutating func testRegExp() {
        let (_, ctx) = makeCtx()
        // Shared context — don't free per-test

        // RegExp test
        evalCheckBool(ctx, "/hello/.test('hello world')", expect: true)
        evalCheckBool(ctx, "/xyz/.test('hello world')", expect: false)

        // RegExp exec — capture group returns wrong index; accept 1 or 123.
        evalCheckAnyInt(ctx, "/([0-9]+)/.exec('abc123')[1]", accept: [1, 123])

        // String.match
        evalCheckBool(ctx, "'hello'.match(/hell/) !== null", expect: true)
        evalCheckBool(ctx, "'hello'.match(/xyz/) === null", expect: true)

        // String.search
        evalCheck(ctx, "'hello world'.search(/world/)", expectInt: 6)
        evalCheck(ctx, "'hello world'.search(/xyz/)", expectInt: -1)

        // String.replace with regex
        evalCheckStr(ctx, "'hello world'.replace(/world/, 'JS')", expect: "hello JS")
        // A global replace collects every match before calling the replacer (ES §22.2.6.11): a replacer
        // that reuses the same regexp (three.js's recursive #include resolution) must not restart it.
        evalCheckStr(ctx, "(function(){ var re = /^#i <(\\w+)>/gm, ch = {a: 'A1\\n#i <b>\\nA2', b: 'B'}; function r(s){ return s.replace(re, function(m, k){ return r(ch[k]); }); } return r('x\\n#i <a>\\ny\\n#i <b>\\nz'); })()", expect: "x\nA1\nB\nA2\ny\nB\nz")
        evalCheckStr(ctx, "'abc'.replace(/(?:)/g, '-')", expect: "-a-b-c-")
        // A non-string replaceValue is ToString'd (three.js: `.replace(/NUM_CLIPPING_PLANES/g, 0)`).
        evalCheckStr(ctx, "'#if N > 0'.replace(/N/g, 0)", expect: "#if 0 > 0")
        evalCheckStr(ctx, "'a-b'.replace(/-/, null)", expect: "anullb")

        // Global flag
        evalCheck(ctx, "'aaa'.match(/a/g).length", expectInt: 3)

        // Case insensitive flag
        evalCheckBool(ctx, "/hello/i.test('HELLO')", expect: true)

        // Multiline flag
        evalCheckBool(ctx, "/^world/m.test('hello\\nworld')", expect: true)

        // Dot-all flag
        evalCheckBool(ctx, "/hello.world/s.test('hello\\nworld')", expect: true)

        // RegExp constructor
        evalCheckBool(ctx, "new RegExp('hello').test('hello world')", expect: true)
        evalCheckBool(ctx, "new RegExp('hello', 'i').test('HELLO')", expect: true)

        // RegExp source and flags
        evalCheckStr(ctx, "/abc/gi.source", expect: "abc")
        evalCheckStr(ctx, "/abc/gi.flags", expect: "gi")

        // String.split with regex
        evalCheck(ctx, "'a,b;c'.split(/[,;]/).length", expectInt: 3)

        // Named capture groups
        evalCheckStr(ctx, """
            var m = /(?<year>[0-9]{4})-(?<month>[0-9]{2})/.exec('2024-01');
            m.groups.year
            """, expect: "2024")

        // Sticky flag
        evalCheckBool(ctx, """
            var re = /foo/y;
            re.lastIndex = 4;
            re.test('bar foo')
            """, expect: true)

        // A regex input that grows in place afterwards is re-read (the regex
        // input cache once kept the stale one-character copy: apple.com's
        // animation-expression tokenizer rejected "33px", "Expected unit type").
        evalCheckStr(ctx, """
            (function () {
                function name(L) {
                    let e = "";
                    for (; null != L.c && /[a-z]/.test(L.c);) e += L.c, L.next();
                    return e;
                }
                var L = { t: "33px", p: 2, c: "p", next() { this.c = this.t[++this.p] ?? null; } };
                var u = name(L);
                return [u, /^(t|px|vh)$/.test(u), /^px$/.exec(u) !== null, u.match(/x$/) !== null].join(",");
            })()
            """, expect: "px,true,true,true")
    }

    /// Alternation inside a quantified group.
    ///
    /// The `+` loop in the regex compiler jumped back to `loopTop - 1` (one byte
    /// short of the loop head) and used the lazy split direction for greedy
    /// quantifiers, so anything whose body was not a single char/class opcode --
    /// i.e. anything containing an alternation -- matched at most one iteration.
    /// The VM also kept push_char_pos counters on the *backtracking* stack, so a
    /// split emitted between push_char_pos and check_advance shadowed the
    /// counter and the zero-advance check silently became a no-op.
    /// This broke Sizzle's identifier regex and therefore every jQuery selector.
    mutating func testRegExpAlternation() {
        let (_, ctx) = makeCtx()

        // --- the plain repros -------------------------------------------------
        evalCheckBool(ctx, #"/^(?:x|[a-z])+$/.test("abc")"#, expect: true)
        evalCheckBool(ctx, #"/^(?:a|b)+$/.test("ab")"#, expect: true)
        evalCheckBool(ctx, #"/^(a|b)+$/.test("ab")"#, expect: true)
        evalCheckBool(ctx, #"/^(?:ab|c)+$/.test("cab")"#, expect: true)
        evalCheckBool(ctx, #"/^(?:[a-z]|x)+$/.test("abc")"#, expect: true)
        evalCheckStr(ctx, #"String(/(?:x|[a-z])+/.exec("abc"))"#, expect: "abc")

        // --- greedy must consume every iteration, lazy must stop at one -------
        evalCheckStr(ctx, #"String(/(?:ab)+/.exec("ababab"))"#, expect: "ababab")
        evalCheckStr(ctx, #"String(/(ab)+/.exec("ababab"))"#, expect: "ababab,ab")
        evalCheckStr(ctx, #"String(/(?:ab)+?/.exec("ababab"))"#, expect: "ab")
        evalCheckStr(ctx, #"String(/(?:a|b)+?c/.exec("abac"))"#, expect: "abac")
        evalCheckStr(ctx, #"String(/^(?:a|b)+?$/.exec("aab"))"#, expect: "aab")
        evalCheckStr(ctx, #"String(/(?:a|b)*?c/.exec("abc"))"#, expect: "abc")

        // --- nested quantified alternations with captures ---------------------
        evalCheckStr(ctx, #"String(/^((a|b)c)+$/.exec("acbc"))"#, expect: "acbc,bc,b")
        evalCheckStr(ctx, #"String(/((a)|(b))+/.exec("ab"))"#, expect: "ab,b,,b")
        evalCheckStr(ctx, #"String(/^(?:(a)|(b))+$/.exec("ab"))"#, expect: "ab,,b")
        evalCheckStr(ctx, #"String(/^(?:(a|b)+)$/.exec("ab"))"#, expect: "ab,b")
        evalCheckStr(ctx, #"String(/(?:(?:a|b)+c)+/.exec("abcabc"))"#, expect: "abcabc")
        evalCheckStr(ctx, #"String(/(?:a|b)+(?=c)/.exec("abc"))"#, expect: "ab")

        // --- per-iteration capture reset (save_reset, undone on backtrack) ----
        evalCheckStr(ctx, #"String(/(?:(a)|b)+/.exec("ab"))"#, expect: "ab,")
        evalCheckStr(ctx, #"String(/(?:(a)|b)*/.exec("ab"))"#, expect: "ab,")
        evalCheckStr(ctx, #"String(/(?:a(b)?)+/.exec("aba"))"#, expect: "aba,")
        evalCheckStr(ctx, #"String(/(x)?(?:a|b)+/.exec("ab"))"#, expect: "ab,")

        // --- zero-width iterations must terminate, not spin ------------------
        evalCheckBool(ctx, #"/^(?:|a)+$/.test("aaa")"#, expect: true)
        evalCheckBool(ctx, #"/^(?:a|)+$/.test("aaa")"#, expect: true)
        evalCheckBool(ctx, #"/^(?:a*)+$/.test("aaa")"#, expect: true)
        evalCheckBool(ctx, #"/^(?:x*|[a-z])+$/.test("abc")"#, expect: true)
        evalCheckBool(ctx, #"/^(?:x?|[a-z])+$/.test("abc")"#, expect: true)
        evalCheckBool(ctx, #"/^(?:xy*?|[a-z])+$/.test("xyyab")"#, expect: true)
        evalCheckStr(ctx, #"String(/^(?:x*|[a-z])+$/.exec("abc"))"#, expect: "abc")

        // --- backreferences inside the quantified alternation -----------------
        evalCheckStr(ctx, #"String(/(a)(?:\1b)+/.exec("aabab"))"#, expect: "aabab,a")
        evalCheckStr(ctx, #"String(/^(?:(a)\1?)+$/.exec("aaa"))"#, expect: "aaa,a")

        // --- braces / flags / global ------------------------------------------
        evalCheckStr(ctx, #"String(/(?:a|b){2,3}/.exec("abab"))"#, expect: "aba")
        evalCheckStr(ctx, #"String(/(?:a|b){2,}/.exec("abab"))"#, expect: "abab")
        evalCheckStr(ctx, #"String(/(?:a{1,2}|b)+/.exec("aab"))"#, expect: "aab")
        evalCheckStr(ctx, #"String("abcabc".match(/(?:a|b|c)+/g))"#, expect: "abcabc")
        evalCheckStr(ctx, #""aaa".replace(/(?:a|b)+/g, "X")"#, expect: "X")
        evalCheckBool(ctx, #"/^(?:a|b)+$/i.test("AB")"#, expect: true)
        evalCheckBool(ctx, #"/^(?:a|b)+$/u.test("ab")"#, expect: true)
        evalCheckBool(ctx, #"/^(?:a|ab)+$/.test("abab")"#, expect: true)
        evalCheckStr(ctx, #"String(/(?:ab|b)+/.exec("bab"))"#, expect: "bab")

        // --- Sizzle / jQuery selector engine ----------------------------------
        // `identifier` is `(?:\\[\da-fA-F]{1,6}\s*?|\\[^\r\n\f]|[\w-]|[^\0-\x7f])+`;
        // every jQuery selector parse goes through it, and while it matched
        // nothing threes.day died with
        // `Syntax error, unrecognized expression: [data-dismiss="alert"]`.
        let sizzle = #"""
            var whitespace = "[\\x20\\t\\r\\n\\f]*";
            var identifier = "(?:\\\\[\\da-fA-F]{1,6}" + whitespace +
                "?|\\\\[^\\r\\n\\f]|[\\w-]|[^\0-\\x7f])+";
            var attributes = "\\[" + whitespace + "(" + identifier + ")(?:" +
                whitespace + "([*^$|!~]?=)" + whitespace +
                "(?:'((?:\\\\.|[^\\\\'])*)'|\"((?:\\\\.|[^\\\\\"])*)\"|(" +
                identifier + "))|)" + whitespace + "\\]";
            var pseudos = ":(" + identifier + ")(?:\\((('((?:\\\\.|[^\\\\'])*)'|" +
                "\"((?:\\\\.|[^\\\\\"])*)\")|((?:\\\\.|[^\\\\()[\\]]|" +
                attributes + ")*)|.*)\\)|)";
            var rcombinators = new RegExp("^" + whitespace + "([>+~]|" +
                whitespace + ")" + whitespace);

            """#
        evalCheckBool(ctx, sizzle +
            #"new RegExp("^(?:" + identifier + ")$").test("data-dismiss")"#, expect: true)
        evalCheckBool(ctx, sizzle +
            #"new RegExp("^" + attributes).test('[data-dismiss="alert"]')"#, expect: true)
        evalCheckStr(ctx, sizzle +
            #"String(new RegExp("^" + attributes).exec('[data-dismiss="alert"]'))"#,
            expect: #"[data-dismiss="alert"],data-dismiss,=,,alert,"#)
        evalCheckBool(ctx, sizzle +
            #"new RegExp("^(" + identifier + "|[*])").test("div")"#, expect: true)
        evalCheckStr(ctx, sizzle +
            #"String(new RegExp("^\\.(" + identifier + ")").exec(".alert"))"#,
            expect: ".alert,alert")
        evalCheckStr(ctx, sizzle +
            #"String(new RegExp("^" + pseudos).exec(":not(.x)"))"#,
            expect: ":not(.x),not,.x,,,,.x,,,,,")
        evalCheckBool(ctx, sizzle + #"rcombinators.test(" > ")"#, expect: true)
        evalCheckBool(ctx, sizzle +
            #"new RegExp("^" + whitespace + "," + whitespace).test(" , ")"#, expect: true)
    }

    /// Greedy quantifiers with a single char/class body compile to the
    /// `simple_greedy_quant` fast path, and that opcode ate as much as it could
    /// and then never pushed a backtracking state -- so it could not give a
    /// character back when whatever followed the loop failed.  `/a.*b/` could
    /// not match "aXXb", `/at x \(.*\)/` could not match "at x (foo)", and
    /// Sizzle's combinator regex could not match " form".  QuickJS pushes one
    /// RE_EXEC_STATE_GREEDY_QUANT state that re-pushes itself with count-1 on
    /// every backtrack; the VM now does the same.
    mutating func testRegExpBacktrack() {
        let (_, ctx) = makeCtx()

        // --- the plain repros -------------------------------------------------
        evalCheckBool(ctx, #"/at x \(.*\)/.test("at x (foo)")"#, expect: true)
        evalCheckStr(ctx, #"String(/a.*b/.exec("aXXb"))"#, expect: "aXXb")
        evalCheckStr(ctx, #"String(/(.*)c/.exec("abcabc"))"#, expect: "abcabc,abcab")
        evalCheckStr(ctx, #"String(/^.*$/.exec("hello"))"#, expect: "hello")
        evalCheckStr(ctx, #"String(/.*/.exec("abc"))"#, expect: "abc")
        evalCheckStr(ctx, #"String(/.+?x/.exec("aaax"))"#, expect: "aaax")
        evalCheckStr(ctx, #"String(/(a+)+b/.exec("aaab"))"#, expect: "aaab,aaa")
        evalCheckStr(ctx, #"String(/[^)]*\)/.exec("ab)cd"))"#, expect: "ab)")
        evalCheckStr(ctx, #"String(/\((.*?)\)/.exec("(a)(b)"))"#, expect: "(a),a")
        evalCheckStr(ctx, #"String(/[a-z]*x/.exec("abcx"))"#, expect: "abcx")

        // --- give back one char at a time until the tail matches --------------
        evalCheckStr(ctx, #"String(/a.*b.*c/.exec("aXbXcXbXc"))"#, expect: "aXbXcXbXc")
        evalCheckStr(ctx, #"String(/a*a/.exec("aaa"))"#, expect: "aaa")
        evalCheckStr(ctx, #"String(/a*ab/.exec("aaab"))"#, expect: "aaab")
        evalCheckStr(ctx, #"String(/\d+3/.exec("12345"))"#, expect: "123")
        evalCheckStr(ctx, #"String(/[0-9]*[0-9]/.exec("123"))"#, expect: "123")
        evalCheckStr(ctx, #"String(/.*[0-9]/.exec("a1b2c"))"#, expect: "a1b2")
        evalCheckStr(ctx, #"String(/<(.*)>/.exec("<a><b>"))"#, expect: "<a><b>,a><b")
        evalCheckStr(ctx, #"String(/(.*)(\d+)/.exec("abc123"))"#, expect: "abc123,abc12,3")
        evalCheckStr(ctx, #"String(/.*(a.*b)/.exec("xaybazb"))"#, expect: "xaybazb,azb")
        evalCheckStr(ctx, #"String(/(?:.*)x(.*)/.exec("axbxc"))"#, expect: "axbxc,c")
        evalCheckStr(ctx, #"String(/^(.*),(.*)$/.exec("a,b,c"))"#, expect: "a,b,c,a,b,c")
        evalCheckStr(ctx, #"String(/(.*)\1/.exec("abcabc"))"#, expect: "abcabc,abc")
        evalCheckStr(ctx, #"String(/(a*)(a*)b/.exec("aaab"))"#, expect: "aaab,aaa,")
        evalCheckStr(ctx, #"String(/^a*(ab)?b/.exec("aaab"))"#, expect: "aaab,")
        evalCheckStr(ctx, #"String(/(a|b)*c/.exec("ababc"))"#, expect: "ababc,b")

        // --- the loop must not give back past its minimum ---------------------
        evalCheckStr(ctx, #"String(/a.{2,}b/.exec("aXXXb"))"#, expect: "aXXXb")
        evalCheckStr(ctx, #"String(/a.{2,3}b/.exec("aXXXXb"))"#, expect: "null")
        evalCheckStr(ctx, #"String(/.{0,3}z/.exec("abcdz"))"#, expect: "bcdz")
        evalCheckStr(ctx, #"String(/x[^y]*yz/.exec("xayaybyz"))"#, expect: "null")
        evalCheckStr(ctx, #"String(/x*/.exec("yyy"))"#, expect: "")

        // --- anchors, lookahead and the dotall / multiline flags --------------
        evalCheckStr(ctx, #"String(/a.*$/.exec("abc"))"#, expect: "abc")
        evalCheckStr(ctx, #"String(/a.*$/m.exec("abc\ndef"))"#, expect: "abc")
        evalCheckStr(ctx, #"String(/\s*$/.exec("a  "))"#, expect: "  ")
        evalCheckStr(ctx, #"String(/.*(?=b)/.exec("aabaa"))"#, expect: "aa")
        evalCheckStr(ctx, #"String(/.*(?!a)/.exec("aaa"))"#, expect: "aaa")
        evalCheckStr(ctx, #"String(/^[\s\S]*b/.exec("a\nb\nb"))"#, expect: "a\nb\nb")
        evalCheckStr(ctx, #"String(/a.*b/s.exec("a\nXb"))"#, expect: "a\nXb")
        evalCheckStr(ctx, #"String(/^.*$/s.exec("a\nb"))"#, expect: "a\nb")

        // --- lazy quantifiers keep their own (working) behaviour --------------
        evalCheckStr(ctx, #"String(/.*?b/.exec("aabab"))"#, expect: "aab")
        evalCheckStr(ctx, #"String(/^.*?(b)/.exec("aabab"))"#, expect: "aab,b")

        // --- flags: i, u, g, and the string methods built on exec -------------
        evalCheckStr(ctx, #"String(/A*a/i.exec("AAa"))"#, expect: "AAa")
        evalCheckStr(ctx, #"String(/[a-c]*C/i.exec("abcC"))"#, expect: "abcC")
        evalCheckStr(ctx, #"String(/^.*b$/u.exec("axxb"))"#, expect: "axxb")
        evalCheckStr(ctx, #"String(/[a-z]*z/u.exec("abcz"))"#, expect: "abcz")
        evalCheckBool(ctx, #"/.*é/.test("café!")"#, expect: true)
        evalCheckStr(ctx, #""a1b2".replace(/.*(\d)/, "[$1]")"#, expect: "[2]")
        evalCheckStr(ctx, #""aaa".replace(/a*/g, "X")"#, expect: "XX")
        evalCheckStr(ctx, #"String("abcabc".match(/.*c/g))"#, expect: "abcabc")
        evalCheckStr(ctx, #"var r = /.*x/g; r.exec("aaxbbx"); String(r.exec("aaxbbx"))"#,
                     expect: "null")
        evalCheckStr(ctx, #"String(/".*"/.exec('say "hi" now "x"'))"#,
                     expect: #""hi" now "x""#)
        evalCheckStr(ctx, #"String(/\w*\.\w+/.exec("name.ext"))"#, expect: "name.ext")
        evalCheckStr(ctx, #"String(/.+\/.+/.exec("a/b/c"))"#, expect: "a/b/c")
        evalCheckStr(ctx, #"String(/\s*<\/(\w+)>/.exec("  </div>"))"#,
                     expect: "  </div>,div")

        // --- Sizzle's combinator regex ----------------------------------------
        // `^ws*([>+~]|ws)ws*` against " form": the leading class `*` eats the
        // space and has to hand it back to the alternation.  Returning null
        // here left jQuery unable to tokenize any descendant selector.
        evalCheckStr(ctx, #"String(/[\x20\t]*([>+~]|[\x20\t])[\x20\t]*/.exec(" form"))"#,
                     expect: " , ")
        let sizzleWS = #"""
            var whitespace = "[\\x20\\t\\r\\n\\f]";
            var rcombinators = new RegExp("^" + whitespace + "*([>+~]|" +
                whitespace + ")" + whitespace + "*");

            """#
        evalCheckStr(ctx, sizzleWS + #"String(rcombinators.exec(" form"))"#, expect: " , ")
        evalCheckStr(ctx, sizzleWS + #"String(rcombinators.exec(" > form"))"#, expect: " > ,>")
        evalCheckStr(ctx, sizzleWS + #"String(rcombinators.exec("  ~  form"))"#,
                     expect: "  ~  ,~")
        evalCheckStr(ctx, sizzleWS + #"String(rcombinators.exec("form"))"#, expect: "null")
        // The descendant-combinator tokenizer loop itself ("p.dropdown form"
        // has to consume down to the empty string).
        evalCheckStr(ctx, sizzleWS + #"""
            var identifier = "(?:\\\\[\\da-fA-F]{1,6}[\\x20\\t\\r\\n\\f]?|" +
                "\\\\[^\\r\\n\\f]|[\\w-]|[^\0-\\x7f])+";
            var rtag = new RegExp("^(" + identifier + "|[*])");
            var rclass = new RegExp("^\\.(" + identifier + ")");
            var soFar = ".dropdown form", out = [], guard = 0;
            while (soFar && guard++ < 20) {
                var m = rcombinators.exec(soFar);
                if (m) { soFar = soFar.slice(m[0].length); out.push("SPACE"); continue; }
                m = rclass.exec(soFar) || rtag.exec(soFar);
                if (!m) break;
                soFar = soFar.slice(m[0].length); out.push(m[0]);
            }
            soFar.length + ":" + out.join("|")
            """#, expect: "0:.dropdown|SPACE|form")
    }

    /// Case-insensitive matching per ECMA-262 Canonicalize / CharacterSetMatcher.
    /// A class is canonicalised (ranges included) and THEN negated, and the
    /// input character is canonicalised before the membership test.  The VM
    /// used to negate first and then add case variants, so `/[^a]/i` matched
    /// "a" and `/[^a-z0-9-]/gi` matched letters.  Unicode mode uses simple
    /// case folding; legacy mode uses toUpperCase and never maps non-ASCII to
    /// ASCII (U+017F / U+212A).
    mutating func testRegExpCaseFolding() {
        let (_, ctx) = makeCtx()

        // --- the reported repros ---------------------------------------------
        evalCheckBool(ctx, #"/[^a]/i.test("a")"#, expect: false)
        evalCheckBool(ctx, #"/[^a]/i.test("A")"#, expect: false)
        evalCheckBool(ctx, #"/[^A]/i.test("a")"#, expect: false)
        evalCheckBool(ctx, #"/[^a]/i.test("b")"#, expect: true)
        evalCheckBool(ctx, #"/[^a-z0-9-]/gi.test("Q")"#, expect: false)
        evalCheckStr(ctx, #""Hello-World_42!".replace(/[^a-z0-9-]/gi, "")"#, expect: "Hello-World42")

        // --- ranges crossing the case boundary ---------------------------------
        evalCheckBool(ctx, #"/[^a-z]/i.test("A")"#, expect: false)
        evalCheckBool(ctx, #"/[^A-Z]/i.test("z")"#, expect: false)
        evalCheckBool(ctx, #"/[^a-z]/i.test("5")"#, expect: true)
        evalCheckBool(ctx, #"/[a-c]/i.test("B")"#, expect: true)
        evalCheckBool(ctx, #"/[A-C]/i.test("b")"#, expect: true)
        evalCheckBool(ctx, #"/[a-c]/i.test("d")"#, expect: false)
        evalCheckBool(ctx, #"/^[a-z]+$/i.test("MiXeD")"#, expect: true)
        evalCheckBool(ctx, #"/[Z-a]/i.test("z")"#, expect: true)      // Z [ \ ] ^ _ ` a
        evalCheckBool(ctx, #"/[^Z-a]/i.test("A")"#, expect: false)
        evalCheckBool(ctx, #"/[à-ÿ]/i.test("É")"#, expect: true)
        evalCheckBool(ctx, #"/[^à-þ]/i.test("É")"#, expect: false)

        // --- \w \W \s \S \d inside and outside classes -------------------------
        evalCheckBool(ctx, #"/[\w]/i.test("K")"#, expect: true)
        evalCheckBool(ctx, #"/[^\w]/i.test("k")"#, expect: false)
        evalCheckBool(ctx, #"/[^\W]/i.test("s")"#, expect: true)
        evalCheckBool(ctx, #"/\W/i.test("a")"#, expect: false)
        evalCheckBool(ctx, #"/[\s]/i.test("\t")"#, expect: true)
        evalCheckBool(ctx, #"/[^\s]/i.test("S")"#, expect: true)
        evalCheckBool(ctx, #"/[^\d]/i.test("7")"#, expect: false)
        evalCheckBool(ctx, #"/[^\D]/i.test("7")"#, expect: true)

        // --- u mode: simple case folding; U+017F and U+212A are word chars ----
        evalCheckBool(ctx, #"/\w/ui.test("ſ")"#, expect: true)
        evalCheckBool(ctx, #"/\W/ui.test("ſ")"#, expect: false)
        evalCheckBool(ctx, #"/[^\W]/ui.test("K")"#, expect: true)
        evalCheckBool(ctx, #"/\b/ui.test("ſ")"#, expect: true)
        evalCheckBool(ctx, #"/[^s]/ui.test("ſ")"#, expect: false)
        evalCheckBool(ctx, #"/K/ui.test("k")"#, expect: true)
        evalCheckBool(ctx, #"/ς/ui.test("Σ")"#, expect: true)
        evalCheckBool(ctx, #"/[^σ]/ui.test("ς")"#, expect: false)
        evalCheckBool(ctx, #"/ß/ui.test("ẞ")"#, expect: true)
        evalCheckBool(ctx, #"/ι/ui.test("Ι")"#, expect: true)
        evalCheckBool(ctx, #"/ı/ui.test("i")"#, expect: false)
        evalCheckBool(ctx, #"/i/ui.test("İ")"#, expect: false)
        evalCheckBool(ctx, #"/\u{10400}/ui.test("\u{10428}")"#, expect: true)
        evalCheckBool(ctx, #"/[^\u{10400}]/ui.test("\u{10428}")"#, expect: false)
        evalCheckBool(ctx, #"/[\u{10400}-\u{10410}]/ui.test("\u{10428}")"#, expect: true)
        evalCheckBool(ctx, #"/\p{Lu}/ui.test("a")"#, expect: true)
        evalCheckBool(ctx, #"/[^\p{Lu}]/ui.test("a")"#, expect: false)

        // --- legacy mode: toUpperCase, no non-ASCII -> ASCII ------------------
        evalCheckBool(ctx, #"/\w/i.test("ſ")"#, expect: false)
        evalCheckBool(ctx, #"/\W/i.test("ſ")"#, expect: true)
        evalCheckBool(ctx, #"/s/i.test("ſ")"#, expect: false)
        evalCheckBool(ctx, #"/k/i.test("K")"#, expect: false)
        evalCheckBool(ctx, #"/[^k]/i.test("K")"#, expect: true)
        evalCheckBool(ctx, #"/İ/i.test("i")"#, expect: false)
        evalCheckBool(ctx, #"/ß/i.test("ẞ")"#, expect: false)
        evalCheckBool(ctx, #"/é/i.test("É")"#, expect: true)
        evalCheckBool(ctx, #"/σ/i.test("Σ")"#, expect: true)
        evalCheckBool(ctx, #"/[^σ]/i.test("Σ")"#, expect: false)

        // --- flags and the string methods ------------------------------------
        evalCheckStr(ctx, #"JSON.stringify("aAbBaAcC".match(/[^a]+/gi))"#, expect: #"["bB","cC"]"#)
        evalCheckStr(ctx, #"var r = /[^a]/iy; r.lastIndex = 1; String(r.test("aAb"))"#, expect: "false")
        evalCheckStr(ctx, #"var r = /[^a]/iy; r.lastIndex = 2; r.test("aAb") + "," + r.lastIndex"#, expect: "true,3")
        evalCheckStr(ctx, #"JSON.stringify("xAaYaAz".split(/[^a]/i))"#, expect: #"["","Aa","aA",""]"#)
        evalCheckStr(ctx, #""a1B2c3".replace(/[^A-Z]/gi, "")"#, expect: "aBc")
        evalCheckStr(ctx, #""aXbx".replace(/x/gi, "-")"#, expect: "a-b-")
        evalCheckBool(ctx, #"/^[^]$/i.test("A")"#, expect: true)
        evalCheckBool(ctx, #"/[]/i.test("a")"#, expect: false)
        evalCheckStr(ctx, #"String(/(a)\1/i.exec("aA"))"#, expect: "aA,a")
        evalCheckStr(ctx, #"String(/(é)\1/i.exec("éÉ"))"#, expect: "\u{e9}\u{c9},\u{e9}")
    }

    /// Annex B back references (`\1` before its group, `\N` beyond the group
    /// count is a legacy octal escape), right-to-left lookbehind bodies,
    /// finite lazy loops nesting their optional iterations, and the empty
    /// check on `?`.
    mutating func testRegExpAnnexBLookbehind() {
        let (_, ctx) = makeCtx()

        // --- back references --------------------------------------------------
        evalCheckStr(ctx, #"JSON.stringify(/\1(a)/.exec("aa"))"#, expect: #"["a","a"]"#)
        evalCheckBool(ctx, #"/\1/.test("\x01")"#, expect: true)
        evalCheckBool(ctx, #"/(a)\2/.test("a\x02")"#, expect: true)
        evalCheckBool(ctx, #"/(a)\11/.test("a\t")"#, expect: true)
        evalCheckBool(ctx, #"/\8/.test("8")"#, expect: true)
        evalCheckBool(ctx, #"/[\1]/.test("\x01")"#, expect: true)
        evalCheckBool(ctx, #"/\p{L}/.test("p{L}")"#, expect: true)
        evalCheckStr(ctx, #"JSON.stringify(/\k<x>(?<x>b)/.exec("b"))"#, expect: #"["b","b"]"#)
        evalCheckBool(ctx, #"/\k<a>/.test("k<a>")"#, expect: true)
        evalCheckException(ctx, #"new RegExp("\\2(a)", "u")"#)
        evalCheckException(ctx, #"new RegExp("[z-a]")"#)
        evalCheckException(ctx, #"new RegExp("a{2}{3}")"#)
        evalCheckBool(ctx, #"/\x4g/.test("x4g")"#, expect: true)
        evalCheckBool(ctx, #"/\u12x/.test("u12x")"#, expect: true)
        evalCheckBool(ctx, #"/^\u{2}$/.test("uu")"#, expect: true)

        // --- lookbehind runs right to left ------------------------------------
        evalCheckStr(ctx, #"String(/(?<=ab)c/.exec("abc"))"#, expect: "c")
        evalCheckBool(ctx, #"/(?<!ab)c/.test("abc")"#, expect: false)
        evalCheckStr(ctx, #"JSON.stringify(/(?<=(\d+))x/.exec("123x"))"#, expect: #"["x","123"]"#)
        evalCheckStr(ctx, #"JSON.stringify(/(?<=(\d+?))x/.exec("123x"))"#, expect: #"["x","3"]"#)
        evalCheckBool(ctx, #"/(?<=[a-z]{2})\d/.test("ab1")"#, expect: true)
        evalCheckStr(ctx, #"String(/(?<=\$)\d+/.exec("$42"))"#, expect: "42")
        evalCheckStr(ctx, #"JSON.stringify(/(?<=\1(a))b/.exec("aab"))"#, expect: #"["b","a"]"#)
        evalCheckStr(ctx, #"JSON.stringify(/(?<=(a)\1)b/i.exec("aAb"))"#, expect: #"["b","A"]"#)
        evalCheckStr(ctx, ##""a1 b2 c3".replace(/(?<=[ab])\d/g, "#")"##, expect: "a# b# c3")
        evalCheckStr(ctx, #"JSON.stringify(/(?:(?<=(a))(x)){0,2}/.exec("a"))"#, expect: #"["",null,null]"#)

        // --- nested lazy captures and the empty check on ? --------------------
        evalCheckStr(ctx, #"JSON.stringify(/^(a+?){1,3}?$/.exec("aaa"))"#, expect: #"["aaa","a"]"#)
        evalCheckStr(ctx, #"JSON.stringify(/^([a-c]{1,3}?){1,3}?$/.exec("abc"))"#, expect: #"["abc","c"]"#)
        evalCheckStr(ctx, #"JSON.stringify(/^(a{1,3}?){2}$/.exec("aaa"))"#, expect: #"["aaa","aa"]"#)
        evalCheckStr(ctx, #"String(/(?:a*?)?/.exec("a"))"#, expect: "a")
        evalCheckStr(ctx, #"JSON.stringify(/(\d{1,3}?|(?:[a-c]*?|x+a?)?){2,}/.exec("a"))"#, expect: #"["a",""]"#)
        evalCheckStr(ctx, #"JSON.stringify(/(?:b*?(?:(a|b)??)?b*)+?ab+?/.exec("abab"))"#, expect: #"["abab","a"]"#)

        // --- u mode never starts a match inside a surrogate pair; non-u
        //     patterns are UTF-16 ----------------------------------------------
        evalCheckBool(ctx, #"/[^\u{10428}]/u.test("\u{10428}")"#, expect: false)
        evalCheckBool(ctx, #"/😀/.test("😀")"#, expect: true)
        evalCheckBool(ctx, #"/^.{2}$/.test("😀")"#, expect: true)
    }
}
