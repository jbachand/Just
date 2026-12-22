// PerfStringMethodsTests — PERF-STRING-METHODS: the fast paths of String.prototype method lookup on primitive
// strings (Runtime/Props.swift justGetV, the call-site cache of VM/PrimitiveGet.swift), charCodeAt / charAt with an
// Int32 position, `s[i]`, split with a string separator (probe + exact-size array) and trim on Latin-1 storage, with
// each guard failing into the generic path. The 48- and 64-byte string blocks are checked in StringTests.
// Every expected value is JavaScriptCore's (system jsc, 2026-12-21), captured by running the same source there.

import XCTest
@testable import Just

final class PerfStringMethodsTests: XCTestCase {
    private func eval(_ source: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let (result, err, _) = JustEngine.run(source: source, filename: "<test>")
        if let err { XCTFail("unexpected error: \(err)", file: file, line: line); return }
        XCTAssertEqual(result, expected, file: file, line: line)
    }

    /// a named key on a primitive string is read off %String.prototype%'s shape; replaced methods, accessors (sloppy and strict receivers), deleted and absent keys, index and symbol keys, a dictionary-mode prototype
    func testMethodLookup() {
        eval("var s='hello', n=0; for (var i=0;i<50;i++) n += s.charCodeAt(i%5); JSON.stringify([n, 'abc'.length, 'abc'.constructor === String, typeof 'abc'.trim, 'abc'.nope, typeof 'abc'[Symbol.iterator], 'abc'.__proto__ === String.prototype, 'abc'.hasOwnProperty('length'), 'abc'['length']])",
             "[5320,3,true,\"function\",null,\"function\",true,true,3]")
        eval("function f(s){ return s.trim(); } var a=[]; a.push(f(' a ')); String.prototype.trim = function(){ return 'T' + this.length + typeof this; }; a.push(f(' a ')); JSON.stringify(a)",
             "[\"a\",\"T3object\"]")
        eval("function f(s){ return s.trim(); } var a=[]; a.push(f(' a ')); String.prototype.trim = function(){ 'use strict'; return typeof this; }; a.push(f(' a ')); JSON.stringify(a)",
             "[\"a\",\"string\"]")
        eval("function f(s){ return s.trim; } var a=[]; a.push(typeof f(' a ')); Object.defineProperty(String.prototype,'trim',{get: function(){ return 'G' + typeof this + this.length; }, configurable: true}); a.push(f(' a ')); Object.defineProperty(String.prototype,'trim',{get: function(){ 'use strict'; return 'S' + typeof this + this.length; }}); a.push(f('abcd')); JSON.stringify(a)",
             "[\"function\",\"Gobject3\",\"Sstring4\"]")
        eval("function f(s){ return s.trim(); } var a=[]; a.push(f(' a ')); delete String.prototype.trim; try { f(' a '); } catch (e) { a.push(e instanceof TypeError); } Object.prototype.trim = function(){ return 'O' + this + typeof this; }; a.push(f(' a ')); JSON.stringify(a)",
             "[\"a\",true,\"O a object\"]")
        eval("function f(s){ return s.zzz; } var a=[]; a.push(f('q')); Object.defineProperty(Object.prototype,'zzz',{get: function(){ 'use strict'; return typeof this + this; }, configurable: true}); a.push(f('q')); String.prototype.zzz = 7; a.push(f('q'), String.prototype.hasOwnProperty('zzz')); Object.defineProperty(String.prototype,'zzz',{value: 8, configurable: true}); a.push(f('q')); JSON.stringify(a)",
             "[null,\"stringq\",\"stringq\",false,8]")
        eval("var a=[]; var s='abc'; a.push(s[1], s[5], s[-1], s['1'], s[1.0], s[1.5]); Object.prototype[5]='o5'; a.push(s[5]); String.prototype[5]='s5'; a.push(s[5], s[2]); String.prototype[-1]='neg'; a.push(s[-1]); JSON.stringify(a)",
             "[\"b\",null,null,\"b\",\"b\",null,\"o5\",\"s5\",\"c\",\"neg\"]")
        eval("var a=[]; var sym=Symbol('k'); String.prototype[sym]='sv'; a.push('x'[sym]); a.push(Object.keys('ab').join()); for (var i=0;i<60;i++) String.prototype['p'+i]=i; a.push('x'.p59, 'x'.p0, 'x'.charAt(0)); for (var i=0;i<60;i+=2) delete String.prototype['p'+i]; a.push('x'.p58, 'x'.p57, 'x'.toUpperCase()); JSON.stringify(a)",
             "[\"sv\",\"0,1\",59,0,\"x\",null,57,\"X\"]")
        eval("var a=[]; var m = 'abc'.charAt; a.push(m.call('xyz', 1)); a.push(String.prototype.charCodeAt.call(12345, 2)); a.push(String.prototype.trim.call({toString: function(){ return '  o  '; }})); try { String.prototype.charAt.call(null, 0); } catch (e) { a.push(String(e)); } try { String.prototype.charCodeAt.call(undefined, 0); } catch (e) { a.push(String(e)); } try { String.prototype.trim.call(undefined); } catch (e) { a.push(String(e)); } JSON.stringify(a)",
             "[\"y\",51,\"o\",\"TypeError: Type error\",\"TypeError: Type error\",\"TypeError: Type error\"]")
    }

    /// the call site's inline cache for `s.name`: a method replaced in place, shape changes of the prototype, accessors, deletes, keys inherited from Object.prototype, sites shared with objects / wrappers / numbers / symbols, megamorphic sites, the three receiver forms (local, this, expression) and `length`
    func testMethodCache() {
        eval("function f(s){ return s.trim(); } var a=[]; for (var i=0;i<5;i++) a.push(f(' a' + i + ' ')); var orig=String.prototype.trim; String.prototype.trim=function(){ return 'R' + this.length; }; a.push(f(' b '), f(' cc ')); String.prototype.trim=orig; a.push(f(' d ')); String.prototype.extra=1; a.push(f(' e ')); Object.defineProperty(String.prototype,'trim',{get: function(){ 'use strict'; var t=this; return function(){ return 'G' + typeof t + t; }; }, configurable: true}); a.push(f(' g '), f(' h ')); Object.defineProperty(String.prototype,'trim',{value: orig, writable: true, configurable: true}); a.push(f(' i ')); delete String.prototype.trim; Object.prototype.trim=function(){ return 'OP' + this; }; a.push(f('j'), f('k')); JSON.stringify(a)",
             "[\"a0\",\"a1\",\"a2\",\"a3\",\"a4\",\"R3\",\"R4\",\"d\",\"e\",\"Gstring g \",\"Gstring h \",\"i\",\"OPj\",\"OPk\"]")
        eval("function g(x){ return x.foo(); } String.prototype.foo=function(){ return 's' + this; }; var objs=[{foo: function(){ return 'o1'; }}, {a: 1, foo: function(){ return 'o2'; }}, 'str', {a: 1, b: 2, foo: function(){ return 'o3'; }}, Object.create({foo: function(){ return 'p4'; }}), 'two', {c: 1, foo: function(){ return 'o5'; }}, {d: 1, foo: function(){ return 'o6'; }}, {e: 1, foo: function(){ return 'o7'; }}, new String('wrapped'), String.prototype]; var a=[]; for (var r=0;r<3;r++) for (var i=0;i<objs.length;i++) a.push(String(g(objs[i]))); JSON.stringify(a)",
             "[\"o1\",\"o2\",\"sstr\",\"o3\",\"p4\",\"stwo\",\"o5\",\"o6\",\"o7\",\"swrapped\",\"s\",\"o1\",\"o2\",\"sstr\",\"o3\",\"p4\",\"stwo\",\"o5\",\"o6\",\"o7\",\"swrapped\",\"s\",\"o1\",\"o2\",\"sstr\",\"o3\",\"p4\",\"stwo\",\"o5\",\"o6\",\"o7\",\"swrapped\",\"s\"]")
        eval("function h(x){ return x.trim; } function k(x){ return x.hasOwnProperty; } var a=[]; for (var i=0;i<4;i++) a.push(h(' a ') === String.prototype.trim, h(String.prototype) === h('z'), k('s') === Object.prototype.hasOwnProperty, k({}) === k('t')); String.prototype.hasOwnProperty=function(){ return 'shadow'; }; a.push(k('s')(), k({}) === Object.prototype.hasOwnProperty, k(String.prototype)()); delete String.prototype.hasOwnProperty; a.push(k('s') === Object.prototype.hasOwnProperty); Object.prototype.hasOwnProperty=function(){ return 'op'; }; a.push(k('s')(), k(7)()); JSON.stringify(a)",
             "[true,true,true,true,true,true,true,true,true,true,true,true,true,true,true,true,\"shadow\",true,\"shadow\",true,\"op\",\"op\"]")
        eval("Object.defineProperty(Object.prototype,'gg',{get: function(){ 'use strict'; return typeof this + ':' + this; }, configurable: true}); Object.defineProperty(Object.prototype,'hh',{get: function(){ return typeof this + ':' + this; }, configurable: true}); function p(x){ return x.gg + '/' + x.hh; } var a=[]; for (var i=0;i<4;i++) a.push(p('s' + i)); a.push(p(5), p(true)); String.prototype.gg='own'; a.push(p('z')); JSON.stringify(a)",
             "[\"string:s0/object:s0\",\"string:s1/object:s1\",\"string:s2/object:s2\",\"string:s3/object:s3\",\"number:5/object:5\",\"boolean:true/object:true\",\"string:z/object:z\"]")
        eval("function viaLocal(v){ var s=v; return s.toUpperCase() + s.length; } function viaArg(){ return this.toUpperCase() + this.length; } function viaStrict(){ 'use strict'; return this.toUpperCase() + this.length + typeof this; } function viaExpr(v, w){ return (v + w).toUpperCase() + (v + w).length; } var a=[]; for (var i=0;i<4;i++) a.push(viaLocal('ab' + i), viaArg.call('cd' + i), viaStrict.call('ef' + i), viaExpr('g', 'h' + i)); try { viaLocal(5); } catch (e) { a.push(e instanceof TypeError); } try { viaLocal(null); } catch (e) { a.push(e instanceof TypeError); } a.push(viaLocal({toUpperCase: function(){ return 'OBJ'; }, length: 9})); JSON.stringify(a)",
             "[\"AB03\",\"CD03\",\"EF03string\",\"GH03\",\"AB13\",\"CD13\",\"EF13string\",\"GH13\",\"AB23\",\"CD23\",\"EF23string\",\"GH23\",\"AB33\",\"CD33\",\"EF33string\",\"GH33\",true,true,\"OBJ9\"]")
        eval("function q(x){ return x.m0 + x.m7; } for (var i=0;i<10;i++) String.prototype['m' + i]='v' + i; var a=[]; a.push(q('a'), q('b')); delete String.prototype.m3; a.push(q('c'), q('d'), 'x'.m3, 'x'.m9); String.prototype.m0='new0'; a.push(q('e')); delete String.prototype.m7; a.push(q('f')); Object.prototype.m7='op7'; a.push(q('g'), q('h')); String.prototype.length=7; a.push('abc'.length, q('ij').length); function len(s){ return s.length; } a.push(len('abcd'), len([1,2]), len({length: 'L'}), len('')); JSON.stringify(a)",
             "[\"v0v7\",\"v0v7\",\"v0v7\",\"v0v7\",null,\"v9\",\"new0v7\",\"new0undefined\",\"new0op7\",\"new0op7\",3,7,4,2,\"L\",0]")
        eval("function n(x){ return x.toFixed; } var a=[]; for (var i=0;i<3;i++) a.push(typeof n(5), typeof n('s'), typeof n(true)); String.prototype.toFixed=function(){ return 'S'; }; a.push(n('s')(), typeof n(1.5), typeof n(Symbol.iterator)); function d(x){ return x.description; } a.push(d(Symbol('desc')), d('s'), d(Symbol('again'))); function t(x){ return x.toString(); } a.push(t('s'), t(5), t(true), t(10n), t('s2')); JSON.stringify(a)",
             "[\"function\",\"undefined\",\"undefined\",\"function\",\"undefined\",\"undefined\",\"function\",\"undefined\",\"undefined\",\"S\",\"function\",\"undefined\",\"desc\",null,\"again\",\"s\",\"5\",\"true\",\"10\",\"s2\"]")
    }

    /// charCodeAt / charAt / fromCharCode: Int32 positions on string receivers, and every other position or receiver through the generic conversions
    func testCharAccess() {
        eval("var s='A\\u00e9z', w='\\u4e00\\ud83d\\ude00b', a=[]; for (var i=-2;i<5;i++) a.push(s.charCodeAt(i), s.charAt(i), w.charCodeAt(i), w.charAt(i)); JSON.stringify(a.map(function(x){ return typeof x === 'number' && x !== x ? 'NaN' : x; }))",
             "[\"NaN\",\"\",\"NaN\",\"\",\"NaN\",\"\",\"NaN\",\"\",65,\"A\",19968,\"一\",233,\"é\",55357,\"\\ud83d\",122,\"z\",56832,\"\\ude00\",\"NaN\",\"\",98,\"b\",\"NaN\",\"\",\"NaN\",\"\"]")
        eval("var s='abcdef', a=[]; var keys=[1.5, -0, NaN, '2', ' 3 ', null, undefined, true, 1e10, -1e10, Infinity, -Infinity, 2147483647, -2147483648, 4294967297, [4], {valueOf: function(){ return 5; }}]; for (var i=0;i<keys.length;i++) a.push(String(s.charCodeAt(keys[i])), s.charAt(keys[i])); a.push(String(s.charCodeAt()), s.charAt()); JSON.stringify(a)",
             "[\"98\",\"b\",\"97\",\"a\",\"97\",\"a\",\"99\",\"c\",\"100\",\"d\",\"97\",\"a\",\"97\",\"a\",\"98\",\"b\",\"NaN\",\"\",\"NaN\",\"\",\"NaN\",\"\",\"NaN\",\"\",\"NaN\",\"\",\"NaN\",\"\",\"NaN\",\"\",\"101\",\"e\",\"102\",\"f\",\"97\",\"a\"]")
        eval("var log=[]; var recv={toString: function(){ log.push('this'); return 'xyz'; }}; var pos={valueOf: function(){ log.push('pos'); return 1; }}; log.push(String.prototype.charCodeAt.call(recv, pos), String.prototype.charAt.call(recv, pos)); try { 'a'.charCodeAt(Symbol()); } catch (e) { log.push(e instanceof TypeError); } try { 'a'.charAt({valueOf: function(){ throw 9; }}); } catch (e) { log.push(e); } JSON.stringify(log)",
             "[\"this\",\"pos\",\"this\",\"pos\",121,\"y\",true,9]")
        eval("var r=''; for (var i=0;i<100;i++) r = r + 'ab' + i; var t = r + r; var u = t + '\\u4e00'; JSON.stringify([t.length, t.charCodeAt(0), t.charCodeAt(t.length-1), t.charAt(290), t[291], u.charCodeAt(u.length-1), u[u.length-1], u[0], u.charAt(3), u[u.length], String(u.charCodeAt(u.length))])",
             "[780,97,57,\"a\",\"b\",19968,\"一\",\"a\",\"a\",null,\"NaN\"]")
        eval("var a=[]; for (var c=0;c<300;c+=37) { var s=String.fromCharCode(c); a.push(s.charCodeAt(0), s.length, s === String.fromCharCode(c), s[0] === s.charAt(0)); } a.push(String.fromCharCode(65.9, 0x10041, -1).length, String.fromCharCode(0x10041), String.fromCharCode('66'), String.fromCharCode().length, String.fromCharCode(-1).charCodeAt(0)); JSON.stringify(a)",
             "[0,1,true,true,37,1,true,true,74,1,true,true,111,1,true,true,148,1,true,true,185,1,true,true,222,1,true,true,259,1,true,true,296,1,true,true,3,\"A\",\"B\",0,65535]")
    }

    /// `s[i]`: units inside the string, and misses, other keys and other receivers through the generic lookup
    func testIndex() {
        eval("var s='hey\\u00ff', w='\\u0100b\\ud83d\\ude00', a=[]; for (var i=-1;i<6;i++) a.push(s[i], w[i]); var o=''; for (var i=0;i<s.length;i++) o += s[i]; a.push(o === s, typeof s[0], s[0] === 'h', w[2].charCodeAt(0), w[3].charCodeAt(0)); JSON.stringify(a)",
             "[null,null,\"h\",\"Ā\",\"e\",\"b\",\"y\",\"\\ud83d\",\"ÿ\",\"\\ude00\",null,null,null,null,true,\"string\",true,55357,56832]")
        eval("var s='abc', a=[]; function g(x, k){ return x[k]; } a.push(g(s,0), g(s,2), g(s,3), g([7,8],1), g(s,'length'), g(s,'0'), g(new String('xyz'),1), g(s,2147483647), g(s,-2147483648), g(s,0.0), g({1:'o'},1), g(s,1)); try { g(null, 0); } catch (e) { a.push(e instanceof TypeError); } JSON.stringify(a)",
             "[\"a\",\"c\",null,8,3,\"a\",\"y\",null,null,\"a\",\"o\",\"b\",true]")
    }

    /// split with a string separator: exact-size results up to the probe, growth beyond it, limits on both sides of it, UTF-16 subjects and separators, coercion order, Symbol.split
    func testSplit() {
        eval("var a=[]; for (var n=0;n<=20;n++) { var parts=[]; for (var i=0;i<n;i++) parts.push('p'+i); var s=parts.join(','); var r=s.split(','); a.push(r.length + ':' + r.join('|')); } JSON.stringify(a)",
             "[\"1:\",\"1:p0\",\"2:p0|p1\",\"3:p0|p1|p2\",\"4:p0|p1|p2|p3\",\"5:p0|p1|p2|p3|p4\",\"6:p0|p1|p2|p3|p4|p5\",\"7:p0|p1|p2|p3|p4|p5|p6\",\"8:p0|p1|p2|p3|p4|p5|p6|p7\",\"9:p0|p1|p2|p3|p4|p5|p6|p7|p8\",\"10:p0|p1|p2|p3|p4|p5|p6|p7|p8|p9\",\"11:p0|p1|p2|p3|p4|p5|p6|p7|p8|p9|p10\",\"12:p0|p1|p2|p3|p4|p5|p6|p7|p8|p9|p10|p11\",\"13:p0|p1|p2|p3|p4|p5|p6|p7|p8|p9|p10|p11|p12\",\"14:p0|p1|p2|p3|p4|p5|p6|p7|p8|p9|p10|p11|p12|p13\",\"15:p0|p1|p2|p3|p4|p5|p6|p7|p8|p9|p10|p11|p12|p13|p14\",\"16:p0|p1|p2|p3|p4|p5|p6|p7|p8|p9|p10|p11|p12|p13|p14|p15\",\"17:p0|p1|p2|p3|p4|p5|p6|p7|p8|p9|p10|p11|p12|p13|p14|p15|p16\",\"18:p0|p1|p2|p3|p4|p5|p6|p7|p8|p9|p10|p11|p12|p13|p14|p15|p16|p17\",\"19:p0|p1|p2|p3|p4|p5|p6|p7|p8|p9|p10|p11|p12|p13|p14|p15|p16|p17|p18\",\"20:p0|p1|p2|p3|p4|p5|p6|p7|p8|p9|p10|p11|p12|p13|p14|p15|p16|p17|p18|p19\"]")
        eval("var s='a,b,,c,d,e,f,g,h,i,j,,'; var a=[]; var lims=[0,1,2,7,8,9,10,12,13,14,100,-1,4294967296,4294967297,undefined,null,'3',2.9,NaN]; for (var i=0;i<lims.length;i++) { var r=s.split(',', lims[i]); a.push(r.length + ':' + r.join('|')); } JSON.stringify(a)",
             "[\"0:\",\"1:a\",\"2:a|b\",\"7:a|b||c|d|e|f\",\"8:a|b||c|d|e|f|g\",\"9:a|b||c|d|e|f|g|h\",\"10:a|b||c|d|e|f|g|h|i\",\"12:a|b||c|d|e|f|g|h|i|j|\",\"13:a|b||c|d|e|f|g|h|i|j||\",\"13:a|b||c|d|e|f|g|h|i|j||\",\"13:a|b||c|d|e|f|g|h|i|j||\",\"13:a|b||c|d|e|f|g|h|i|j||\",\"0:\",\"1:a\",\"13:a|b||c|d|e|f|g|h|i|j||\",\"0:\",\"3:a|b|\",\"2:a|b\",\"0:\"]")
        eval("var a=[]; function t(s, sep, lim){ var r = lim === undefined ? s.split(sep) : s.split(sep, lim); a.push(r.length + ':' + JSON.stringify(r)); } t('', ','); t('', ''); t('abc', ''); t('abc', '', 2); t('abc', undefined); t('abc', undefined, 0); t('abc'); t('abc', 'abc'); t('abc', 'abcd'); t(',', ','); t(',,', ','); t('a', ','); t('a--b--c----d', '--'); t('a--b--c----d', '--', 3); t('aXbXc', 'x'); t('1,2', 44); t('anullb', null); t('x', 'x'); t('xx', 'x'); JSON.stringify(a)",
             "[\"1:[\\\"\\\"]\",\"0:[]\",\"3:[\\\"a\\\",\\\"b\\\",\\\"c\\\"]\",\"2:[\\\"a\\\",\\\"b\\\"]\",\"1:[\\\"abc\\\"]\",\"0:[]\",\"1:[\\\"abc\\\"]\",\"2:[\\\"\\\",\\\"\\\"]\",\"1:[\\\"abc\\\"]\",\"2:[\\\"\\\",\\\"\\\"]\",\"3:[\\\"\\\",\\\"\\\",\\\"\\\"]\",\"1:[\\\"a\\\"]\",\"5:[\\\"a\\\",\\\"b\\\",\\\"c\\\",\\\"\\\",\\\"d\\\"]\",\"3:[\\\"a\\\",\\\"b\\\",\\\"c\\\"]\",\"1:[\\\"aXbXc\\\"]\",\"1:[\\\"1,2\\\"]\",\"2:[\\\"a\\\",\\\"b\\\"]\",\"2:[\\\"\\\",\\\"\\\"]\",\"3:[\\\"\\\",\\\"\\\",\\\"\\\"]\"]")
        eval("var a=[]; var w='\\u4e00,b,\\u00e9\\u00e9,\\u4e8c\\u4e09,z'; var r=w.split(','); a.push(r.length, r.join('|'), r[1] === 'b', r[2] === '\\u00e9\\u00e9'); var r2='a\\u4e00b\\u4e00c\\u4e00\\u4e00d'.split('\\u4e00'); a.push(r2.length, r2.join('|')); var r3='a\\u4e00b'.split('b'); a.push(r3.join('|')); var r4='abcabc'.split('\\u4e00'); a.push(r4.length, r4[0] === 'abcabc'); var big=[]; for (var i=0;i<1000;i++) big.push(i % 7 === 0 ? '' : 'v' + i); var r5=big.join(';;').split(';;'); a.push(r5.length, r5[0], r5[1], r5[999], r5[994], r5.join(';;') === big.join(';;')); JSON.stringify(a)",
             "[5,\"一|b|éé|二三|z\",true,true,5,\"a|b|c||d\",\"a一|\",1,true,1000,\"\",\"v1\",\"v999\",\"\",true]")
        eval("var r='a,b,c'.split(','); r.push('d'); r.length = 2; r[5]='z'; var r2='a,b,c,d,e,f,g,h,i,j,k'.split(','); r2.push('l'); r2.unshift('0'); var r3='a,b,c,d,e,f,g,h'.split(',', 8); r3.push('x'); var r4='q'.split(); r4.push(1, 2, 3); JSON.stringify([r, r2, r3, r4, Array.isArray(r2), Object.getPrototypeOf(r2) === Array.prototype, Object.keys(r3).join()])",
             "[[\"a\",\"b\",null,null,null,\"z\"],[\"0\",\"a\",\"b\",\"c\",\"d\",\"e\",\"f\",\"g\",\"h\",\"i\",\"j\",\"k\",\"l\"],[\"a\",\"b\",\"c\",\"d\",\"e\",\"f\",\"g\",\"h\",\"x\"],[\"q\",1,2,3],true,true,\"0,1,2,3,4,5,6,7,8\"]")
        eval("var log=[]; var sep={toString: function(){ log.push('sep'); return ','; }}; var lim={valueOf: function(){ log.push('lim'); return 2; }}; var recv={toString: function(){ log.push('this'); return 'a,b,c'; }}; log.push(String.prototype.split.call(recv, sep, lim).join('|')); var sp={}; sp[Symbol.split]=function(s, l){ log.push('sym', typeof s, l); return 'custom'; }; log.push('a,b'.split(sp, 5)); try { String.prototype.split.call(null, ','); } catch (e) { log.push(String(e)); } log.push('a1b2c'.split(/\\d/).join('|')); JSON.stringify(log)",
             "[\"this\",\"lim\",\"sep\",\"a|b\",\"sym\",\"string\",5,\"custom\",\"TypeError: String.prototype.split requires that |this| not be null or undefined\",\"a|b|c\"]")
    }

    /// trim / trimStart / trimEnd on Latin-1 and UTF-16 storage, and the split + trim workload itself
    func testTrim() {
        eval("var ws='\\t\\n\\v\\f\\r \\u00a0'; var a=[]; var s=ws+'a b'+ws; a.push(s.trim(), s.trimStart().length, s.trimEnd().length, s.trimLeft() === s.trimStart(), s.trimRight() === s.trimEnd(), ws.trim().length, ''.trim().length, 'x'.trim(), ' x '.trim(), 'ab'.trim() === 'ab', ' \\u0085x\\u0085 '.trim().length, '\\u00a0\\u00a0y'.trim(), ' \\u00e9 '.trim(), ' a\\u00a0b '.trim().length); JSON.stringify(a)",
             "[\"a b\",10,10,true,true,0,0,\"x\",\"x\",true,3,\"y\",\"é\",3]")
        eval("var ws='\\ufeff\\u2028\\u2029\\u3000\\u1680\\u2000\\u200a\\u202f\\u205f \\t\\u00a0'; var a=[]; var s=ws+'\\u4e00 b'+ws; a.push(s.trim(), s.trimStart().length, s.trimEnd().length, ws.trim().length, ('\\u3000a\\u3000').trim(), ('\\u3000a\\u3000').trim().length, ('\\u200bq\\u200b').trim().length, ('\\u180eq').trim().length, (' \\u4e00').trim() === '\\u4e00', ('\\u3000ab\\u3000').trim() === 'ab', ('\\u4e00x').trim().length); JSON.stringify(a)",
             "[\"一 b\",15,15,0,\"a\",1,3,2,true,true,2]")
        eval("var csv=[]; for (var i=0;i<40;i++) csv.push('  Name' + i + ', ' + (i % 90) + ' , city' + (i % 30) + ' ,tag' + i + ' '); var text=csv.join('\\n'); var s=0, names=[]; var lines=text.split('\\n'); for (var i=0;i<lines.length;i++) { var f=lines[i].split(','); var name=f[0].trim(); var age=parseInt(f[1].trim(), 10); var city=f[2].trim().toLowerCase(); if (name.startsWith('Name') && city.indexOf('city') === 0) s += age; s += name.length + f[3].slice(0, 3).length; if (i % 13 === 0) names.push(name + '/' + city + '/' + f[3]); } JSON.stringify([s, lines.length, names])",
             "[1130,40,[\"Name0/city0/tag0 \",\"Name13/city13/tag13 \",\"Name26/city26/tag26 \",\"Name39/city9/tag39 \"]]")
    }
}
