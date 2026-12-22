// JustTierPortCases.swift — TEST-08: the JeffJS Just-tier test programs (Tests/JeffJSTests/Just*.swift: CoverageA,
// CoverageB, Class, Suspension, With, Eval, P2, Eager, Frames) rebased onto the standalone Just engine, plus extra frame /
// Error.stack / Function.caller cases ("Frames+"). Generated once from the JeffJS sources; edit by hand from now on.
//
// Every expected value was captured from the system jsc
// (/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc) the way JustTierPortTests runs the case:
//   c  the script's completion value, String()ed      (jsc: print(String(load("s.js"))))
//   r  the global R after the script ran as "s.js"    (jsc: s.js post.js, post = print(String(R)))
//   o  `__out.join("|")` after the job queue drained  (jsc: pre.js s.js post.js, pre defines __out / L, post drains)
//   m  as o, the program evaluated as a module
// JSC and the JeffJS interpreter disagree on 7 cases; the JSC answer is the expected one here (engine texts are JSC's):
// texts of `in` on a primitive, derived-constructor returns, private-name brand checks; async-generator job order;
// `eval("this") === eval("this")` in a sloppy function called with a primitive this (true: boxed once); a rejected
// for-await next() does not close the iterator; `fn.caller` seen from a native (Array.prototype.map) caller is not the
// function that called the native.
// Left out: the JeffJS host hook `__dynamicImport` cases (Just's import() goes through its module loader: ModuleTests),
// the tier-only checks (justState, interpreter activations, freed bytecode, opcode skeleton, lowered-code counts),
// and JustTierGCTests' collection-inside-frames shape, which CycleCollectorTests.testCollectionInsideFrames already has
// (its throwing variant is JustTierPortTests.testCollectionInsideFramesThatThrow).

nonisolated struct JustTierPortCase: Sendable {
    nonisolated enum Mode: Sendable { case c, r, o, m }
    let group: String
    let name: String
    let mode: Mode
    let src: String
    let want: String
    var key: String { group + "/" + name }
}

nonisolated let justTierPortCases: [JustTierPortCase] = [
    JustTierPortCase(group: "CoverageA", name: "array literal with a hole", mode: .c,
        src: ##"String((function(a){ var r = [a, a + 1, , a * 2]; return r.length + ":" + (2 in r) + ":" + JSON.stringify(r); })(3))"##,
        want: ##"4:false:[3,4,null,6]"##),
    JustTierPortCase(group: "CoverageA", name: "empty array literals are distinct", mode: .c,
        src: ##"String((function(){ var a = [], b = []; return (a !== b) + ":" + Array.isArray(a) + ":" + a.length; })())"##,
        want: ##"true:true:0"##),
    JustTierPortCase(group: "CoverageA", name: "empty object elements are not the sentinel", mode: .c,
        src: ##"String((function(o){ return JSON.stringify([{}, o, [], {}]); })({}))"##,
        want: ##"[{},{},[],{}]"##),
    JustTierPortCase(group: "CoverageA", name: "trailing elision", mode: .c,
        src: ##"String((function(x){ var r = [x, , ]; return r.length + ":" + (1 in r); })(1))"##,
        want: ##"2:false"##),
    JustTierPortCase(group: "CoverageA", name: "nested array literals in a loop", mode: .c,
        src: ##"String((function(){ var s = 0; for (var i = 0; i < 50; i++){ var a = [i, i + 1, [i]]; s += a[0] + a[2][0]; } return s; })())"##,
        want: ##"2450"##),
    JustTierPortCase(group: "CoverageA", name: "rest parameter, fewer and more args", mode: .c,
        src: ##"String((function f(a, ...r){ return r.length + ":" + r.join(); })(1, 2, 3))"##,
        want: ##"2:2,3"##),
    JustTierPortCase(group: "CoverageA", name: "rest parameter is a real array", mode: .c,
        src: ##"String((function f(...r){ r.push(9); return JSON.stringify(r) + ":" + Array.isArray(r); })(1, 2))"##,
        want: ##"[1,2,9]:true"##),
    JustTierPortCase(group: "CoverageA", name: "rest after a reassigned named parameter", mode: .c,
        src: ##"String((function f(a, ...r){ a = 7; return r[0] + ":" + a; })(1, 2))"##,
        want: ##"2:7"##),
    JustTierPortCase(group: "CoverageA", name: "apply spreads into a rest parameter", mode: .c,
        src: ##"String((function(){ function g(a, b, ...r){ return r.length + ":" + r; } return g.apply(null, [1, 2, 3, 4, 5]); })())"##,
        want: ##"3:3,4,5"##),
    JustTierPortCase(group: "CoverageA", name: "regexp literal is a fresh object each evaluation", mode: .c,
        src: ##"String((function(){ function g(){ return /a+/gi; } return (g() !== g()) + ":" + g().source + ":" + g().flags + ":" + g().lastIndex; })())"##,
        want: ##"true:a+:gi:0"##),
    JustTierPortCase(group: "CoverageA", name: "regexp literal matches", mode: .c,
        src: ##"String((function(s){ return /b+/gi.exec(s)[0] + ":" + /x/.flags; })("aBBc"))"##,
        want: ##"BB:"##),
    JustTierPortCase(group: "CoverageA", name: "delete own and inherited, array and object", mode: .c,
        src: ##"String((function(){ var o = { x: 1 }; var a = [1, 2]; return (delete o.x) + ":" + ("x" in o) + ":" + (delete a[0]) + ":" + (0 in a) + ":" + (delete o.missing); })())"##,
        want: ##"true:false:true:false:true"##),
    JustTierPortCase(group: "CoverageA", name: "in operator over keys, arrays, inheritance", mode: .c,
        src: ##"String((function(){ function h(k, o){ return k in o; } var a = [1, , 3]; var inh = Object.create({ p: 1 }); return [h("x", {x:1}), h("y", {x:1}), h(0, [1]), h(1, a), h("length", []), h("p", inh)].join(); })())"##,
        want: ##"true,false,true,false,true,true"##),
    JustTierPortCase(group: "CoverageA", name: "in on a primitive right side throws TypeError", mode: .c,
        src: ##"String((function(){ try { return ("x" in 5); } catch (e) { return String(e); } })())"##,
        want: ##"TypeError: 5 is not an Object. (evaluating '"x" in 5')"##),
    JustTierPortCase(group: "CoverageA", name: "object literal method, getter, setter, computed, proto", mode: .c,
        src: ##"String((function(a, b){ var o = { m(){ return 1; }, get g(){ return 2; }, set g(v){ this.sv = v; }, [a]: b, __proto__: { p: 9 } }; o.g = 5; return o.m() + ":" + o.g + ":" + o.sv + ":" + o[a] + ":" + o.p; })("k", 7))"##,
        want: ##"1:2:5:7:9"##),
    JustTierPortCase(group: "CoverageA", name: "method and accessor names", mode: .c,
        src: ##"String((function(){ var o = { m(){}, get g(){}, set s(v){}, ["c" + 1](){} }; return o.m.name + ":" + Object.getOwnPropertyDescriptor(o, "g").get.name + ":" + o.c1.name; })())"##,
        want: ##"m:get g:c1"##),
    JustTierPortCase(group: "CoverageA", name: "super in an object-literal method", mode: .c,
        src: ##"String((function(){ var o = { __proto__: { h(){ return "P"; } }, m(){ return super.h() + this.k; }, k: "Q" }; return o.m(); })())"##,
        want: ##"PQ"##),
    JustTierPortCase(group: "CoverageA", name: "computed keys of several kinds, and names", mode: .c,
        src: ##"String((function(k, v){ var o = { [k]: v, [k + "2"]: function(){}, [1]: "a", [2.5]: "b" }; return JSON.stringify(o) + ":" + o[k + "2"].name; })("a", 1))"##,
        want: ##"{"1":"a","a":1,"2.5":"b"}:a2"##),
    JustTierPortCase(group: "CoverageA", name: "a computed __proto__ key is a plain property", mode: .c,
        src: ##"String((function(){ var o = { ["__proto__"]: 5 }; return (Object.getPrototypeOf(o) === Object.prototype) + ":" + o.__proto__; })())"##,
        want: ##"true:5"##),
    JustTierPortCase(group: "CoverageA", name: "__proto__ with a non-object is ignored", mode: .c,
        src: ##"String((function(){ var o = { __proto__: 5, a: 1 }; return (Object.getPrototypeOf(o) === Object.prototype) + ":" + o.a; })())"##,
        want: ##"true:1"##),
    JustTierPortCase(group: "CoverageA", name: "object spread merges own enumerable properties", mode: .c,
        src: ##"String((function(o){ return JSON.stringify({ a: 0, ...o, b: 2 }); })({ a: 1, c: 3 }))"##,
        want: ##"{"a":1,"c":3,"b":2}"##),
    JustTierPortCase(group: "CoverageA", name: "object spread of null and a primitive", mode: .c,
        src: ##"String((function(){ return JSON.stringify({ ...null, ...undefined, ...[7, 8], x: 1 }); })())"##,
        want: ##"{"0":7,"1":8,"x":1}"##),
    JustTierPortCase(group: "CoverageA", name: "object rest in destructuring", mode: .c,
        src: ##"String((function(o){ var { a, ...r } = o; return a + ":" + JSON.stringify(r); })({ a: 1, b: 2, c: 3 }))"##,
        want: ##"1:{"b":2,"c":3}"##),
    JustTierPortCase(group: "CoverageA", name: "a getter that throws in a spread propagates", mode: .c,
        src: ##"String((function(){ try { var r = { ...{ get x(){ throw new RangeError("spreadget"); } } }; return r; } catch (e) { return String(e); } })())"##,
        want: ##"RangeError: spreadget"##),
    JustTierPortCase(group: "CoverageA", name: "instanceof across builtins and bound functions", mode: .c,
        src: ##"String((function(){ function h(a, b){ return a instanceof b; } function C(){} var bc = C.bind(null); return [h([], Array), h({}, Array), h(new C(), bc), h(h, Function)].join(); })())"##,
        want: ##"true,false,true,true"##),
    JustTierPortCase(group: "CoverageA", name: "instanceof with a non-callable right side throws", mode: .c,
        src: ##"String((function(){ try { return ({} instanceof 5); } catch (e) { return String(e); } })())"##,
        want: ##"TypeError: Right hand side of instanceof is not an object"##),
    JustTierPortCase(group: "CoverageA", name: "instanceof honours Symbol.hasInstance", mode: .c,
        src: ##"String((function(){ var B = { [Symbol.hasInstance](v){ return v === 1; } }; return (1 instanceof B) + ":" + (2 instanceof B); })())"##,
        want: ##"true:false"##),
    JustTierPortCase(group: "CoverageA", name: "exponentiation, numbers and coercion", mode: .c,
        src: ##"String((function(){ function p(a, b){ return a ** b; } return [p(2, 10), p("3", 2), p(2, 0.5)].join(); })())"##,
        want: ##"1024,9,1.4142135623730951"##),
    JustTierPortCase(group: "CoverageA", name: "exponentiation assignment", mode: .c,
        src: ##"String((function(a){ a **= 3; return a; })(2))"##,
        want: ##"8"##),
    JustTierPortCase(group: "CoverageA", name: "optional chaining and nullish", mode: .c,
        src: ##"String((function(){ function h(o){ return (o?.x?.y) + ":" + (o ?? "d"); } return [h(null), h({ x: { y: 1 } }), h({})].join(); })())"##,
        want: ##"undefined:d,1:[object Object],undefined:[object Object]"##),
    JustTierPortCase(group: "CoverageA", name: "logical assignment operators", mode: .c,
        src: ##"String((function(o){ o.x ??= 1; o.y ||= 2; o.z &&= 3; return JSON.stringify(o); })({ z: 9, y: 0 }))"##,
        want: ##"{"z":3,"y":2,"x":1}"##),
    JustTierPortCase(group: "CoverageA", name: "checked let store and temporal dead zone", mode: .c,
        src: ##"String((function(){ try { x = 2; let x = 1; return x; } catch (e) { return String(e).slice(0, 20); } })())"##,
        want: ##"ReferenceError: Cann"##),
    JustTierPortCase(group: "CoverageA", name: "swap through array destructuring", mode: .c,
        src: ##"String((function(){ var a = 1, b = 2; [a, b] = [b, a]; return a + ":" + b; })())"##,
        want: ##"2:1"##),
    JustTierPortCase(group: "CoverageB", name: "B00", mode: .c,
        src: ##"function f(){ try { return "try" } finally { return "finally" } } f()"##,
        want: ##"finally"##),
    JustTierPortCase(group: "CoverageB", name: "B01", mode: .c,
        src: ##"function f(){ try { throw new Error("x") } finally { return "finally" } } f()"##,
        want: ##"finally"##),
    JustTierPortCase(group: "CoverageB", name: "B02", mode: .c,
        src: ##"function f(){ var s=""; try { s+="t"; return s } finally { s+="f" } } f()"##,
        want: ##"t"##),
    JustTierPortCase(group: "CoverageB", name: "B03", mode: .c,
        src: ##"function f(){ var s=""; try { try { throw 1 } finally { s+="inner" } } catch(e){ s+="c"+e } return s } f()"##,
        want: ##"innerc1"##),
    JustTierPortCase(group: "CoverageB", name: "B04", mode: .c,
        src: ##"function f(){ var s=""; for (var i=0;i<5;i++){ try { if (i==1) continue; if (i==3) break; s+=i } finally { s+="f" } } return s } f()"##,
        want: ##"0ff2ff"##),
    JustTierPortCase(group: "CoverageB", name: "B05", mode: .c,
        src: ##"function f(){ var s=""; out: for (var i=0;i<3;i++){ try { for (var j=0;j<3;j++){ try { if (j==1) continue out; s+=j } finally { s+="a" } } } finally { s+="b" } } return s } f()"##,
        want: ##"0aab0aab0aab"##),
    JustTierPortCase(group: "CoverageB", name: "B06", mode: .c,
        src: ##"function f(){ var s=0; for (var k=0;k<1000;k++){ try { if (k%3==0) throw k; s+=1 } catch (e) { s+=2 } } return s } f()"##,
        want: ##"1334"##),
    JustTierPortCase(group: "CoverageB", name: "B07", mode: .c,
        src: ##"function f(){ try { undeclaredXyz } catch (e) { return e.name } } f()"##,
        want: ##"ReferenceError"##),
    JustTierPortCase(group: "CoverageB", name: "B08", mode: .c,
        src: ##"function f(){ try { JSON.parse("{bad") } catch (e) { return e.name } } f()"##,
        want: ##"SyntaxError"##),
    JustTierPortCase(group: "CoverageB", name: "B09", mode: .c,
        src: ##"function f(o){ try { return o.x } catch (e) { return "caught " + e.message } } f({ get x(){ throw new Error("getter") } })"##,
        want: ##"caught getter"##),
    JustTierPortCase(group: "CoverageB", name: "B10", mode: .c,
        src: ##"function g(){ throw new RangeError("deep") } function f(){ try { g() } catch (e) { return e.message } } f()"##,
        want: ##"deep"##),
    JustTierPortCase(group: "CoverageB", name: "B11", mode: .c,
        src: ##"function g(n){ try { if (n == 0) throw n; return g(n - 1) } finally { cnt++ } } var cnt=0; function f(){ try { g(10) } catch (e) { return cnt + ":" + e } } f()"##,
        want: ##"11:0"##),
    JustTierPortCase(group: "CoverageB", name: "B12", mode: .c,
        src: ##"var A=[]; function h(){ A.push(1); return g() } function g(){ throw "through" } function f(){ try { h() } catch (e) { return e + A.length } } f()"##,
        want: ##"through1"##),
    JustTierPortCase(group: "CoverageB", name: "B13", mode: .c,
        src: ##"function f(){ var x=1; var h=function(){ return x }; try { x=2; throw 0 } catch (e) { x=3 } return h() } f()"##,
        want: ##"3"##),
    JustTierPortCase(group: "CoverageB", name: "B14", mode: .c,
        src: ##"function f(){ throw 42 } var r; try { f() } catch (e) { r = "c" + e } r"##,
        want: ##"c42"##),
    JustTierPortCase(group: "CoverageB", name: "B15", mode: .c,
        src: ##"function f(o){ try { o.q() } catch (e) { var r = delete o.a?.b; return r + ":" + JSON.stringify(o) } } [f({a:{b:1}}), f({a:null}), f({})].join("|")"##,
        want: ##"true:{"a":{}}|true:{"a":null}|true:{}"##),
    JustTierPortCase(group: "CoverageB", name: "B16", mode: .c,
        src: ##"function f(o, k){ return [delete o.a?.[k], delete o.z?.[k], delete o.m?.().k, delete o.n?.().k, delete o.a?.b?.c, JSON.stringify(o.a)].join() } f({a:{x:1, b:null}, m(){ return {k:1} }}, "x")"##,
        want: ##"true,true,true,true,true,{"b":null}"##),
    JustTierPortCase(group: "CoverageB", name: "B17", mode: .c,
        src: ##"function g(v){ return {} } function f(o){ return [delete g(o.x), "x" in o, delete o?.m(), "m" in o].join() } f({x:1, m(){ return 1 }})"##,
        want: ##"true,true,true,true"##),
    JustTierPortCase(group: "CoverageB", name: "B19", mode: .c,
        src: ##"var dv = 1; globalThis.dw = 2; function f(){ return [delete dv, delete dw, typeof dw, delete dnope].join() } f()"##,
        want: ##"false,true,undefined,true"##),
    JustTierPortCase(group: "CoverageB", name: "B20", mode: .c,
        src: ##"function c(){ return c.caller } function f(){ return [String(function*(){ yield c() }().next().value), c() === f].join() } f()"##,
        want: ##"null,true"##),
    JustTierPortCase(group: "CoverageB", name: "B21", mode: .c,
        src: ##"var o = {wdx: 1}; var wdg = 2; function f(){ with (o) { return [delete wdx, delete wdg, delete wdzz, typeof wdx, typeof wdg].join() } } f() + "|" + JSON.stringify(o)"##,
        want: ##"true,false,true,undefined,number|{}"##),
    JustTierPortCase(group: "CoverageB", name: "B22", mode: .c,
        src: ##"globalThis.niche = 7; var u = { niche: 8, [Symbol.unscopables]: { niche: true } }; function f(){ with (u) { return delete niche } } [f(), u.niche, "niche" in globalThis].join()"##,
        want: ##"true,8,false"##),
    JustTierPortCase(group: "CoverageB", name: "B23", mode: .c,
        src: ##"function f(o){ var r=""; for (var k in o) r+=k+","; return r } f({b:1, a:2, 1:3, 0:4})"##,
        want: ##"0,1,b,a,"##),
    JustTierPortCase(group: "CoverageB", name: "B24", mode: .c,
        src: ##"function f(o){ var r=""; for (var k in o) r+=k+","; return r } var p={inh:1}; var o=Object.create(p); o.own=2; f(o)"##,
        want: ##"own,inh,"##),
    JustTierPortCase(group: "CoverageB", name: "B25", mode: .c,
        src: ##"function f(a){ var r=""; for (var k in a) r+=k+","; return r } f([1,,3,,5])"##,
        want: ##"0,2,4,"##),
    JustTierPortCase(group: "CoverageB", name: "B26", mode: .c,
        src: ##"function f(o){ var r=""; for (var k in o) r+=k+","; return "r="+r } f(null)+f(undefined)+f(5)"##,
        want: ##"r=r=r="##),
    JustTierPortCase(group: "CoverageB", name: "B27", mode: .c,
        src: ##"function f(o){ var n=0; for (var k in o) { if (k=="c") break; n++ } return n } f({a:1,b:2,c:3,d:4})"##,
        want: ##"2"##),
    JustTierPortCase(group: "CoverageB", name: "B28", mode: .c,
        src: ##"function f(a){ var s=0; for (var x of a) s+=x; return s } f([1,2,3,4])"##,
        want: ##"10"##),
    JustTierPortCase(group: "CoverageB", name: "B29", mode: .c,
        src: ##"function f(m){ var s=""; for (var [k,v] of m) s+=k+"="+v+";"; return s } f(new Map([["a",1],["b",2]]))"##,
        want: ##"a=1;b=2;"##),
    JustTierPortCase(group: "CoverageB", name: "B30", mode: .c,
        src: ##"var log=""; function mk(n){ return { [Symbol.iterator](){ var i=0; return { next(){ return {value:++i, done:i>n} }, return(){ log+="R"; return {} } } } } } function f(it){ for (var x of it) { if (x==3) return "ret"+x } } f(mk(5))+log"##,
        want: ##"ret3R"##),
    JustTierPortCase(group: "CoverageB", name: "B31", mode: .c,
        src: ##"var log=""; function mk(n){ return { [Symbol.iterator](){ var i=0; return { next(){ return {value:++i, done:i>n} }, return(){ log+="R"; return {} } } } } } function f(it){ try { for (var x of it) { if (x==2) throw "boom" } } catch (e) { return e+log } } f(mk(5))"##,
        want: ##"boomR"##),
    JustTierPortCase(group: "CoverageB", name: "B32", mode: .c,
        src: ##"var log=""; function mk(n){ return { [Symbol.iterator](){ var i=0; return { next(){ return {value:++i, done:i>n} }, return(){ log+="R"; return {} } } } } } function f(it){ var n=0; for (var x of it) n++; return n+":"+log } f(mk(3))"##,
        want: ##"3:"##),
    JustTierPortCase(group: "CoverageB", name: "B33", mode: .c,
        src: ##"function f(it){ try { for (var x of it) { throw "body" } } catch (e) { return e } } f({ [Symbol.iterator](){ return { next(){ return {value:1, done:false} }, return(){ throw new Error("rt") } } } })"##,
        want: ##"body"##),
    JustTierPortCase(group: "CoverageB", name: "B34", mode: .c,
        src: ##"function f(x){ try { for (var y of x) {} } catch (e) { return e.name } } f({})"##,
        want: ##"TypeError"##),
    JustTierPortCase(group: "CoverageB", name: "B35", mode: .c,
        src: ##"function f(a, b){ return arguments.length } "" + f() + f(1) + f(1,2) + f(1,2,3)"##,
        want: ##"0123"##),
    JustTierPortCase(group: "CoverageB", name: "B36", mode: .c,
        src: ##"function f(a, b){ arguments[0] = 9; return a } f(1, 2)"##,
        want: ##"9"##),
    JustTierPortCase(group: "CoverageB", name: "B37", mode: .c,
        src: ##"function f(a, b){ a = 7; return arguments[0] } f(1, 2)"##,
        want: ##"7"##),
    JustTierPortCase(group: "CoverageB", name: "B38", mode: .c,
        src: ##"function f(a, b){ b = 7; return "r=" + arguments[1] } f(1)"##,
        want: ##"r=undefined"##),
    JustTierPortCase(group: "CoverageB", name: "B39", mode: .c,
        src: ##"function f(a, b){ "use strict"; arguments[0] = 9; a = 5; return arguments[0] + ":" + a } f(1, 2)"##,
        want: ##"9:5"##),
    JustTierPortCase(group: "CoverageB", name: "B40", mode: .c,
        src: ##"function f(a){ return Object.prototype.toString.call(arguments) + typeof arguments.callee } f(1)"##,
        want: ##"[object Arguments]function"##),
    JustTierPortCase(group: "CoverageB", name: "B41", mode: .c,
        src: ##"function f(a){ "use strict"; try { return arguments.callee } catch (e) { return e.name } } f(1)"##,
        want: ##"TypeError"##),
    JustTierPortCase(group: "CoverageB", name: "B42", mode: .c,
        src: ##"function f(a){ var g = () => arguments[0]; a = "changed"; return g() } f("orig")"##,
        want: ##"changed"##),
    JustTierPortCase(group: "CoverageB", name: "B43", mode: .c,
        src: ##"function f(a, ...rest){ return rest.length + ":" + rest.join() } f(1,2,3) + "|" + f(1)"##,
        want: ##"2:2,3|0:"##),
    JustTierPortCase(group: "CoverageB", name: "B44", mode: .c,
        src: ##"function f(){ return typeof new.target } f()"##,
        want: ##"undefined"##),
    JustTierPortCase(group: "CoverageB", name: "B45", mode: .c,
        src: ##"function f(){ var h = () => this; return typeof h() } f.call("str")"##,
        want: ##"object"##),
    JustTierPortCase(group: "Class", name: "hierarchyThreeDeep", mode: .c,
        src: ##"""
JSON.stringify((function () {
  class A { constructor(x) { this.x = x; } m() { return "A" + this.x; } get g() { return "g" + this.x; } }
  class B extends A { constructor(x) { super(x * 2); this.y = 1; } m() { return super.m() + "B"; } get g() { return super.g + "B"; } }
  class C extends B { constructor() { super(5); this.z = this.x + this.y; } m() { return super.m() + "C"; } }
  globalThis.A = A; globalThis.B = B; globalThis.C = C;
  var s = 0; for (var i = 0; i < 200; i++) { var c = new C(); s += c.z; }
  var c = new C();
  return [s, c.x, c.y, c.z, c.m(), c.g, c instanceof A, Object.getPrototypeOf(c) === C.prototype].join();
})())
"""##,
        want: ##""2200,10,1,11,A10BC,g10B,true,true""##),
    JustTierPortCase(group: "Class", name: "superPropertySetAndStatic", mode: .c,
        src: ##"""
JSON.stringify((function () {
  class A { set v(x) { this._v = x * 10; } get v() { return this._v; } static s() { return "A" + this.name; } }
  class B extends A { m() { super.v = 4; super.w = 5; return this._v + ":" + this.w + ":" + super.v; } static s() { return super.s() + "!"; } }
  globalThis.A = A; globalThis.B = B;
  return [new B().m(), B.s()].join();
})())
"""##,
        want: ##""40:5:40,AB!""##),
    JustTierPortCase(group: "Class", name: "derivedReturnsAndThisBeforeSuper", mode: .c,
        src: ##"""
JSON.stringify((function () {
  class P {}
  function t(f) { try { return JSON.stringify(f()); } catch (e) { return e.constructor.name + ":" + e.message; } }
  class O extends P { constructor() { super(); return { o: 1 }; } }
  class N extends P { constructor() { super(); return 7; } }
  class U extends P { constructor() { return undefined; } }
  class K extends P { constructor() { return { k: 2 }; } }
  class E extends P { constructor() { this.x = 1; super(); } }
  class D extends P { constructor() { super(); super(); } }
  class R extends P { constructor() { var g = () => this; var m; try { g(); } catch (e) { m = e.message; } super(); this.r = [m, g() === this].join("|"); } }
  globalThis.A = O; globalThis.B = D;
  return [t(() => new O()), t(() => new N()), t(() => new U()), t(() => new K()), t(() => new E()), t(() => new D()), new R().r].join(";");
})())
"""##,
        want: ##""{\"o\":1};TypeError:Cannot return a non-object type in the constructor of a derived class N.;ReferenceError:'super()' must be called in derived constructor before accessing |this| or returning non-object.;{\"k\":2};ReferenceError:'super()' must be called in derived constructor before accessing |this| or returning non-object.;ReferenceError:'super()' can't be called more than once in a constructor.;'super()' must be called in derived constructor before accessing |this| or returning non-object.|true""##),
    JustTierPortCase(group: "Class", name: "privateNamesAndBrands", mode: .c,
        src: ##"""
JSON.stringify((function () {
  class A {
    #x = 1; static #c = 0;
    #m() { return 42; } get #p() { return this.#x; } set #p(v) { this.#x = v * 2; }
    static has(o) { return #x in o; } inc() { this.#x++; return this.#x; } call() { return this.#m(); }
    acc() { this.#p = 5; return this.#p; } static count() { return ++A.#c; }
    static get(o) { return o.#x; } static callOn(o) { return o.#m(); }
  }
  globalThis.A = A;
  function t(f) { try { return f(); } catch (e) { return e.constructor.name + ":" + e.message; } }
  var a = new A();
  return [a.inc(), a.call(), a.acc(), A.has(a), A.has({}), A.count(), A.count(),
          t(() => A.get({})), t(() => A.callOn({}))].join();
})())
"""##,
        want: ##""2,42,10,true,false,1,2,TypeError:Cannot access invalid private field (evaluating 'o.#x'),TypeError:Cannot access private method or acessor (evaluating 'o.#m')""##),
    JustTierPortCase(group: "Class", name: "fieldsStaticBlocksArrows", mode: .c,
        src: ##"""
JSON.stringify((function () {
  class A { static x = 1; static y = A.x + 1; static { this.z = this.y * 10; } f = 1; g = this.f + 1; h = () => this.g; }
  class B extends A { k = this.g + 1; constructor() { super(); this.w = this.k; } }
  globalThis.A = A; globalThis.B = B;
  var b = new B(); var h = b.h;
  return [A.x, A.y, A.z, h(), b.k, b.w].join();
})())
"""##,
        want: ##""1,2,20,2,3,3""##),
    JustTierPortCase(group: "Class", name: "callWithoutNewAndNewTarget", mode: .c,
        src: ##"""
JSON.stringify((function () {
  function t(f) { try { return f(); } catch (e) { return e.constructor.name + ":" + e.message; } }
  class A { constructor() { this.t = new.target === A ? "A" : new.target.name; } }
  class B extends A {}
  class Other {}
  var X = class {};
  function F(x) { this.x = x; this.nt = new.target; }
  globalThis.A = A; globalThis.B = B;
  var o = Reflect.construct(A, [], Other), b = Reflect.construct(B, [], Other), f = Reflect.construct(F, [4], Other);
  return [t(() => A()), t(() => A.call({})), t(() => X()), new A().t, new B().t, o.t, o instanceof Other,
          b.t, b instanceof Other, f.x, f.nt === Other, F(1) === undefined].join();
})())
"""##,
        want: ##""TypeError:Cannot call a class constructor A without |new|,TypeError:Cannot call a class constructor A without |new|,TypeError:Cannot call a class constructor without |new|,A,B,Other,true,Other,true,4,true,true""##),
    JustTierPortCase(group: "Class", name: "plainConstructorsAndBuiltins", mode: .c,
        src: ##"""
JSON.stringify((function () {
  function Pt(x, y) { this.x = x; this.y = y; } Pt.prototype.len = function () { return this.x + this.y; };
  function P() { return { z: 9 }; } function Q() { return 5; }
  class L extends Array { sum() { var s = 0; for (var i = 0; i < this.length; i++) s += this[i]; return s; } }
  class E extends Error { constructor(m) { super(m); this.name = "E"; } }
  class S { constructor(a, b) { this.s = a + b; } } class T extends S { constructor(...r) { super(...r); } }
  globalThis.A = Pt; globalThis.B = S;
  var s = 0; for (var i = 0; i < 100; i++) s += new Pt(i, 1).len();
  var l = new L(); l.push(1, 2, 3); var e = new E("boom");
  return [s, new P().z, new Q() instanceof Q, l.sum(), l instanceof L, Array.isArray(l), e.name + e.message, e instanceof E, new T(1, 2).s].join();
})())
"""##,
        want: ##""5050,9,true,6,true,true,Eboom,true,3""##),
    JustTierPortCase(group: "Suspension", name: "next with sent values, return value", mode: .o,
        src: ##"function* g(){ var x = yield 1; var y = yield x + 1; return x + y } var it=g(); L(JSON.stringify(it.next(5)), JSON.stringify(it.next(10)), JSON.stringify(it.next(20)), JSON.stringify(it.next(30)))"##,
        want: ##"{"value":1,"done":false} {"value":11,"done":false} {"value":30,"done":true} {"done":true}"##),
    JustTierPortCase(group: "Suspension", name: "a loop of yields", mode: .o,
        src: ##"function* g(n){ for (var i=0;i<n;i++) yield i*i } var s=0; var it=g(6); var r; while (!(r=it.next()).done) s+=r.value; L(s)"##,
        want: ##"55"##),
    JustTierPortCase(group: "Suspension", name: "return() and throw() from outside", mode: .o,
        src: ##"function* g(){ yield 1; yield 2; return 3 } var it=g(); L(JSON.stringify(it.next()), JSON.stringify(it.return(9)), JSON.stringify(it.next())); function* g2(){ yield 1; yield 2 } var i2=g2(); i2.next(); try { i2.throw(new Error("boom")) } catch (e) { L("caught", e.message) } L(JSON.stringify(i2.next()))"##,
        want: ##"{"value":1,"done":false} {"value":9,"done":true} {"done":true}|caught boom|{"done":true}"##),
    JustTierPortCase(group: "Suspension", name: "throw() and return() before the first next()", mode: .o,
        src: ##"function* g(){ yield 1 } var it=g(); try { it.throw(7) } catch (e) { L("thrown", e) } L(JSON.stringify(it.next())); var i2=g(); L(JSON.stringify(i2.return(4)), JSON.stringify(i2.next()))"##,
        want: ##"thrown 7|{"done":true}|{"value":4,"done":true} {"done":true}"##),
    JustTierPortCase(group: "Suspension", name: "yield* to a generator, to iterables, to an iterator with return()", mode: .o,
        src: ##"function* inner(){ var x = yield "a"; yield "b" + x; return "r" } function* g(){ var v = yield* inner(); yield v } var it=g(); L([it.next().value, it.next(1).value, it.next().value, JSON.stringify(it.next())].join()); function* g3(){ yield* "xy"; yield* inner() } var a=[]; for (var it3=g3(), r; !(r=it3.next()).done;) a.push(r.value); L(a.join()); function* g4(){ yield* 5 } try { g4().next() } catch (e) { L(e.constructor.name) }"##,
        want: ##"a,b1,r,{"done":true}|x,y,a,bundefined|TypeError"##),
    JustTierPortCase(group: "Suspension", name: "return() through a yield* delegate runs its finally", mode: .o,
        src: ##"function* inner(){ try { yield 1; yield 2 } finally { L("inner finally") } } function* g(){ yield* inner() } var it=g(); it.next(); L(JSON.stringify(it.return(5)))"##,
        want: ##"inner finally|{"value":5,"done":true}"##),
    JustTierPortCase(group: "Suspension", name: "closures over generator locals and arguments across yields", mode: .o,
        src: ##"function* g(){ var n = 0; var f = function(){ return n }; yield f; n = 5; yield f; n = 7 } var it=g(); var f1 = it.next().value; L(f1()); it.next(); L(f1()); it.next(); L(f1()); function* h(a, b){ var inc = () => ++a; yield inc(); yield inc() + b; yield a } var i2=h(1, 10); L(i2.next().value, i2.next().value, i2.next().value); function* k(){ for (let i=0;i<3;i++) { yield () => i } } var fs=[]; for (var i3=k(), x; !(x=i3.next()).done;) fs.push(x.value); L(fs.map(f => f()).join())"##,
        want: ##"0|5|7|2 13 3|0,1,2"##),
    JustTierPortCase(group: "Suspension", name: "this, sent values inside expressions, many generators", mode: .o,
        src: ##"function* g(){ yield this } L(g.call(undefined).next().value === globalThis); function* gs(){ "use strict"; yield this } L(gs.call(5).next().value); function* ge(){ return (yield 1) + (yield 2) } var it=ge(); it.next(); it.next(10); L(it.next(20).value); function* go(){ var o = { a: yield "k" }; return o.a } var i2=go(); i2.next(); L(i2.next(3).value); var s=0; for (var k=0;k<200;k++){ var i3=ge(); s += i3.next().value + i3.next(1).value } L(s)"##,
        want: ##"true|5|30|3|600"##),
    JustTierPortCase(group: "Suspension", name: "async: ordering against promise jobs", mode: .o,
        src: ##"async function f(n){ L("s"+n); await 0; L("m"+n); await 0; L("e"+n) } f(1); f(2); Promise.resolve().then(()=>L("p1")).then(()=>L("p2")); L("sync")"##,
        want: ##"s1|s2|sync|m1|m2|p1|e1|e2|p2"##),
    JustTierPortCase(group: "Suspension", name: "async: values, rejections, thenables, adoption", mode: .o,
        src: ##"async function f(x){ var a = await x; var b = await Promise.resolve(a + 1); return a + b } f(5).then(v => L("sum", v)); async function r(){ await Promise.reject(new Error("rej2")) } r().then(v => L("no"), e => L("rejected", e.message)); async function t(){ return await thenable } var thenable = { then(res){ res(42) } }; t().then(v => L("thenable", v)); async function ad(){ return Promise.resolve(9) } ad().then(v => L("adopted", v)); async function lp(n){ var s = 0; for (var i = 0; i < n; i++) s += await i; return s } lp(10).then(v => L("loop", v))"##,
        want: ##"rejected rej2|sum 11|thenable 42|adopted 9|loop 45"##),
    JustTierPortCase(group: "Suspension", name: "async: closures, methods, nested calls", mode: .o,
        src: ##"async function f(){ var n = 0; var g = () => n; await null; n = 3; return g() } f().then(v => L("closure", v)); async function a(x){ var add = (y) => x += y; await null; add(2); await null; return x } a(1).then(v => L("arg", v)); var obj = { v: 7, async m(){ await null; return this.v } }; obj.m().then(v => L("method", v)); async function inner(){ await null; return 2 } async function outer(){ var p = await inner(); var q = await inner(); return p * q } outer().then(v => L("nested", v))"##,
        want: ##"closure 3|method 7|arg 3|nested 4"##),
    JustTierPortCase(group: "Suspension", name: "async generators: for await, sent values, yield*", mode: .o,
        src: ##"async function* g(){ yield 1; yield 2; return 3 } (async () => { var a = []; for await (var x of g()) a.push(x); L(a.join()) })(); async function* h(){ var x = yield 1; yield x * 2 } var it=h(); it.next().then(r => { L(JSON.stringify(r)); return it.next(21) }).then(r => L(JSON.stringify(r))); async function* inner(){ yield "i1"; yield "i2" } async function* d(){ yield* inner(); yield "o" } (async () => { var a=[]; for await (var v of d()) a.push(v); L(a.join()) })()"##,
        want: ##"{"value":1,"done":false}|{"value":42,"done":false}|1,2|i1,i2,o"##),
    JustTierPortCase(group: "Suspension", name: "async generators: await inside, throw(), job order", mode: .o,
        src: ##"var log=[]; async function* g(){ log.push("g1"); yield 1; log.push("g2"); await null; log.push("g3"); yield 2 } var it=g(); it.next().then(()=>log.push("n1")); it.next().then(()=>log.push("n2")); Promise.resolve().then(()=>log.push("p")); async function* t(){ yield 1 } var i2=t(); i2.next(); i2.throw(new Error("agt")).catch(e => L("ag throw", e.message)); Promise.resolve().then(()=>0).then(()=>0).then(()=>0).then(()=>0).then(()=>L(log.join()))"##,
        want: ##"ag throw agt|g1,g2,p,n1,g3,n2"##),
    JustTierPortCase(group: "With", name: "reads through the object, the prototype and the scope", mode: .o,
        src: ##"var x = "global"; function wr(o){ with (o) { return x } } L(wr({x:"own"}), wr({}), wr(Object.create({x:"proto"})))"##,
        want: ##"own global proto"##),
    JustTierPortCase(group: "With", name: "writes to the object, to a shadowed local and to a global", mode: .o,
        src: ##"function ww(o){ var x = 5; with (o) { x = 2 } return x + ":" + o.x } function wc(o){ var x = 5; with (o) { x += 1; x++ } return x + ":" + o.x } function wy(o){ with (o) { y = 3 } return o.y } L(ww({}), ww({x:1}), wc({}), wc({x:1}), wy({y:0}), typeof wy({}), typeof y)"##,
        want: ##"2:undefined 5:2 7:undefined 5:3 3 undefined number"##),
    JustTierPortCase(group: "With", name: "nested with: the inner object first", mode: .o,
        src: ##"function wn(o){ with (o) { with ({y: "in"}) { return x + y } } } L(wn({x:"out", y:"no"}))"##,
        want: ##"outin"##),
    JustTierPortCase(group: "With", name: "calls through the with object use it as this", mode: .o,
        src: ##"var obj = { v: 7, m(){ return this === obj ? this.v : "bad" } }; function wm(o){ with (o) { return m() } } L(wm(obj))"##,
        want: ##"7"##),
    JustTierPortCase(group: "With", name: "a proxy with-object: has decides", mode: .o,
        src: ##"var log = []; var p = new Proxy({x: 1}, { has(t, k){ log.push("has:" + String(k)); return k in t } }); function wp(o){ with (o) { return x } } L(wp(p), log.join())"##,
        want: ##"1 has:x"##),
    JustTierPortCase(group: "With", name: "a throwing getter, a primitive and null", mode: .o,
        src: ##"function wg(o){ with (o) { return x } } try { wg({ get x(){ throw new Error("getter threw") } }) } catch (e) { L("caught", e.message) } function wl(o){ with (o) { return length } } L(wl("abc"), wl([1, 2])); try { wl(null) } catch (e) { L(e.constructor.name) }"##,
        want: ##"caught getter threw|3 2|TypeError"##),
    JustTierPortCase(group: "Eval", name: "sloppy eval: a var leaks into the function, locals are written", mode: .o,
        src: ##"function ev1(a){ var y = 2; eval("var x = a + y; y = 5"); return x + ":" + y } L(ev1(1), ev1(2))"##,
        want: ##"3:5 4:5"##),
    JustTierPortCase(group: "Eval", name: "strict eval: its own var scope", mode: .o,
        src: ##"function ev2(){ "use strict"; var q = 1; eval("var z = 3; q = 7"); return typeof z + q } L(ev2())"##,
        want: ##"undefined7"##),
    JustTierPortCase(group: "Eval", name: "eval reads and writes arguments; mapped arguments", mode: .o,
        src: ##"function ev3(a, b){ eval("a = a * 10; b = 'B'"); return a + b + arguments[0] + arguments.length } function ev4(a){ arguments[0] = 9; return eval("a") + eval("arguments[0] = 4; a") } L(ev3(2, 3), ev3(4), ev4(1))"##,
        want: ##"20B202 40B401 13"##),
    JustTierPortCase(group: "Eval", name: "eval in closures, closures made by eval", mode: .o,
        src: ##"function ev5(){ var n = 0; var inc = function(){ return eval("++n") }; inc(); inc(); return eval("n") + ":" + inc() } function ev6(a){ var g = eval("(function(){ return a })"); a = 5; return g() } function ev7(){ var r = []; for (let i = 0; i < 3; i++) r.push(eval("(() => i)")); return r.map(g => g()).join() } L(ev5(), ev6(1), ev7())"##,
        want: ##"2:3 5 0,1,2"##),
    JustTierPortCase(group: "Eval", name: "eval that throws: runtime error, syntax error, Error.stack", mode: .o,
        src: ##"function ev8(){ try { eval("null.x") } catch (e) { return e.constructor.name } } function ev9(){ try { eval("var = 1") } catch (e) { return e.name } } function ev10(){ return eval("new Error('s').stack").split("\n").slice(0, 2).join(",") } L(ev8(), ev9(), ev10())"##,
        want: ##"TypeError SyntaxError eval code@,eval@[native code]"##),
    JustTierPortCase(group: "Eval", name: "nested, indirect, shadowed and spread eval", mode: .o,
        src: ##"var x = "g"; function ev11(x){ return eval("eval('x + 1') * 2") } function ev12(){ var x = "l"; return (0, eval)("x") + eval("x") } function ev13(eval){ return eval("q") } function ev14(a){ return eval(...["a + 1"]) } L(ev11(3), ev12(), ev13(function(s){ return "called " + s }), ev14(4))"##,
        want: ##"8 gl called q 5"##),
    JustTierPortCase(group: "Eval", name: "this and new.target inside eval", mode: .o,
        src: ##"function ev15(){ return typeof eval("this") + (eval("this") === eval("this")) } function F(){ this.t = eval("new.target") === F } L(ev15.call(5), new F().t)"##,
        want: ##"objecttrue true"##),
    JustTierPortCase(group: "Eval", name: "eval code with a loop, global eval declarations", mode: .o,
        src: ##"function ev16(){ return eval("var t = 0; for (var i = 0; i < 1000; i++) t += i; t") } (0, eval)("var gx = 5"); L(ev16(), gx)"##,
        want: ##"499500 5"##),
    JustTierPortCase(group: "Eval", name: "for await over a sync iterable and an async generator", mode: .o,
        src: ##"async function fa1(){ var r = []; for await (var v of [1, Promise.resolve(2), 3]) r.push(v); return r.join() } async function* gen(){ yield 1; await null; yield 2 } async function fa2(){ var s = 0; for await (const v of gen()) s += v; return s } fa1().then(v => L("a", v)); fa2().then(v => L("b", v))"##,
        want: ##"b 3|a 1,2,3"##),
    JustTierPortCase(group: "Eval", name: "for await: break and throw close the iterator; a rejected next()", mode: .o,
        src: ##"var log = []; function mk(rej){ return { [Symbol.asyncIterator](){ var i = 0; return { next(){ log.push("n"); return rej ? Promise.reject(new Error("nx")) : Promise.resolve({ value: i++, done: false }) }, return(){ log.push("r"); return {} } } } } } async function fa3(){ for await (var v of mk()) { if (v == 1) break } try { for await (var v of mk()) throw new Error("t") } catch (e) {} try { for await (var v of mk(true)) {} } catch (e) { log.push(e.message) } return log.join() } fa3().then(v => L(v))"##,
        want: ##"n,n,r,n,r,n,nx"##),
    JustTierPortCase(group: "Eval", name: "lazy data literal in a function", mode: .o,
        src: ##"var fl = eval("(function fl(){ return {a:[" + Array.from({length: 5000}, (_, i) => i).join() + "], b:{c:1}} })"); var o1 = fl(); var o2 = fl(); L(o1.a.length, o1.a[4999], o1 !== o2, JSON.stringify(o2.b))"##,
        want: ##"5000 4999 true {"c":1}"##),
    JustTierPortCase(group: "P2", name: "delete of global names", mode: .o,
        src: ##"var dv = 1; globalThis.dw = 2; let dl = 3; function dg1(){ return [delete dv, delete dw, typeof dw, delete dnope, delete dl, typeof dl].join() } L(dg1(), dg1())"##,
        want: ##"false,true,undefined,true,false,number false,true,undefined,true,false,number"##),
    JustTierPortCase(group: "P2", name: "debugger statements", mode: .o,
        src: ##"function db1(a){ debugger; var b = a + 1; debugger; return b } L(db1(1), db1(41))"##,
        want: ##"2 42"##),
    JustTierPortCase(group: "P2", name: "async yield*: async and sync sources, the inner return value", mode: .o,
        src: ##"async function* ay1(){ yield 1; await null; yield 2; return "r" } async function* ay2(){ var r = yield* ay1(); yield r; yield* [3, Promise.resolve(4)] } async function ay3(){ var a = []; for await (var v of ay2()) a.push(v); return a.join() } ay3().then(v => L(v))"##,
        want: ##"1,2,r,3,4"##),
    JustTierPortCase(group: "P2", name: "async yield*: return() and throw() forwarded to the inner generator", mode: .o,
        src: ##"async function* ay4(){ try { yield 1; yield 2 } catch (e) { yield "caught " + e } finally { L("inner finally") } } async function* ay5(){ yield* ay4() } var i1 = ay5(); i1.next().then(r => { L(r.value); return i1.return("x") }).then(r => { L(JSON.stringify(r)); var i2 = ay5(); return i2.next().then(() => i2.throw("E")) }).then(r => L(r.value))"##,
        want: ##"1|inner finally|{"value":"x","done":true}|caught E"##),
    JustTierPortCase(group: "P2", name: "fn.caller through tier frames: direct, chains, arguments.callee.caller", mode: .o,
        src: ##"function c1(){ return c1.caller } function cf(){ return c1() === cf } function cg(){ return cf() } function c2(){ return arguments.callee.caller === cg2 } function cg2(){ return c2() } function c3(){ var a = [], c = c3.caller; while (c && a.length < 6) { a.push(c.name); c = c.caller } return a.join(">") } function ch(){ return c3() } function ci(){ return ch() } L(String(c1()), cf(), cg(), cg2(), ci())"##,
        want: ##"null true true true ch>ci"##),
    JustTierPortCase(group: "P2", name: "fn.caller: strict, generator, async, native and getter callers; fn.arguments", mode: .o,
        src: ##"function c4(){ return c4.caller } function cs(){ "use strict"; return c4() } function cn(){ return [1].map(c4)[0] } var co = { get p(){ return c4() } }; function cgt(){ return co.p } function ca(a, b){ return ca.arguments.length + ":" + Array.prototype.join.call(ca.arguments) + ":" + c5(9) } function c5(x){ return c5.arguments[0] + "/" + (c5.caller === ca) } async function cas(){ await null; L("async", String(c4())) } L(String(cs()), String(function*(){ yield c4() }().next().value), cn() === cn, typeof cgt(), ca(1, 2, 3)); cas()"##,
        want: ##"null null false function 3:1,2,3:9/true|async null"##),
    JustTierPortCase(group: "P2", name: "fn.caller through call / apply / Reflect.apply, eval and a resumed generator", mode: .o,
        src: ##"function c6(){ return c6.caller === c7 } function c7(){ return [c6.call(null), c6.apply(null, []), Reflect.apply(c6, null, []), eval("c6()")].join() } function c8(){ return c8.caller ? c8.caller.name : "null" } function* cgn(){ yield 1; yield c8() } var it = cgn(); it.next(); function c9(){ return it.next().value } L(c7(), c9())"##,
        want: ##"true,true,true,false null"##),
    JustTierPortCase(group: "P2", name: "module code: functions, import.meta", mode: .m,
        src: ##"export function mf1(n){ let s = 0; for (let i = 0; i < n; i++) s += i; return s } function mf2(){ return typeof import.meta } L(mf1(10), mf1(20), mf2())"##,
        want: ##"45 190 object"##),
    JustTierPortCase(group: "Eager", name: "global code and functions called once", mode: .o,
        src: ##"var g = 1; function once(a){ return a + g } function twice(a){ return a * 2 } L(once(1), twice(2), twice(3))"##,
        want: ##"2 4 6"##),
    JustTierPortCase(group: "Eager", name: "nested and lazily compiled functions, closures, a function never called", mode: .o,
        src: ##"function outer(n){ var k = 3; function inner(x){ return x + k + n } return inner(1) + [1,2,3].map(function(v){ return v * k }).join() } function never(){ return 1 } L(outer(5), typeof never)"##,
        want: ##"93,6,9 function"##),
    JustTierPortCase(group: "Eager", name: "direct and indirect eval, new Function", mode: .o,
        src: ##"function de(a){ var b = 2; return eval("a + b") } var ie = (0, eval)("(function(){ return 'ind' })")(); var nf = new Function("a", "b", "return a + b"); L(de(1), ie, nf(2, 3), eval("1 + 1"))"##,
        want: ##"3 ind 5 2"##),
    JustTierPortCase(group: "Eager", name: "generators, async functions, classes, getters", mode: .o,
        src: ##"function* gen(){ yield 1; yield 2 } async function af(){ await null; return "a" } class C { constructor(x){ this.x = x } get dbl(){ return this.x * 2 } static s(){ return "s" } } var it = gen(); L([...gen()].join(), it.next().value, new C(4).dbl, C.s()); af().then(v => L(v))"##,
        want: ##"1,2 1 8 s|a"##),
    JustTierPortCase(group: "Eager", name: "exceptions, Error.stack, fn.caller", mode: .o,
        src: ##"function thrower(){ throw new Error("x") } function cat(){ try { thrower() } catch (e) { return e.message + " " + e.stack.split("\n").length } } function who(){ return who.caller && who.caller.name } function call(){ return who() } L(cat(), call())"##,
        want: ##"x 3 call"##),
    JustTierPortCase(group: "Eager", name: "Error.stack and error text from freed functions", mode: .o,
        src: ##"function e1(o){ return o.a.b } function e2(o){ return e1(o) } function e3(){ try { e2({}) } catch (x) { return x.message + "|" + x.stack } } function e4(f){ try { f() } catch (x) { return x.message } } function e5(){ try { null.x } catch (x) { return x.message + "|" + x.line + ":" + x.column } } L(e3(), e4(undefined), e4(function(){ return new 1 }), e5())"##,
        want: ##"""
undefined is not an object (evaluating 'o.a.b')|e1@s.js:1:27
e2@s.js:1:57
e3@s.js:1:86
global code@s.js:1:302 f is not a function. (In 'f()', 'f' is undefined) 1 is not a constructor (evaluating 'new 1') null is not an object (evaluating 'null.x')|1:228
"""##),
    JustTierPortCase(group: "Eager", name: "strict tail calls in stacks, fn.caller", mode: .o,
        src: ##"function t1(){ return new Error("t").stack } function t2(){ "use strict"; return t1() } function t3(){ return t2() } function c1(){ return c1.caller && c1.caller.name } function c2(){ return c1() } L(t3(), c2())"##,
        want: ##"""
t1@s.js:1:32
t3@s.js:1:113
global code@s.js:1:203 c2
"""##),
    JustTierPortCase(group: "Eager", name: "generators and async functions resumed after their bytecode was freed", mode: .o,
        src: ##"function* g1(){ var x = yield 1; try { yield x * 2 } finally { L("fin") } return "r" } async function a1(){ var v = await Promise.resolve(3); var w = await 4; return v + w } async function* ag(){ yield 1; await null; yield 2 } var it = g1(); L(it.next().value, it.next(5).value, JSON.stringify(it.return(9))); var it2 = g1(); it2.next(); L(it2.next(1).value, JSON.stringify(it2.next())); a1().then(v => L("a1", v)); (async () => { var o = []; for await (var v of ag()) o.push(v); L("ag", o.join()) })()"##,
        want: ##"fin|1 10 {"value":9,"done":true}|fin|2 {"value":"r","done":true}|a1 7|ag 1,2"##),
    JustTierPortCase(group: "Eager", name: "lazily compiled bodies and closures", mode: .o,
        src: ##"function lz(n){ var acc = []; for (var i = 0; i < n; i++) { acc.push(function(k){ return function(){ return k * i } }(i)) } return acc.map(function(f){ return f() }).join() + "|" + new Error("lz").stack.split("\n")[0] } L(lz(3), lz(4))"##,
        want: ##"0,3,6|lz@s.js:1:191 0,4,8,12|lz@s.js:1:191"##),
    JustTierPortCase(group: "Eager", name: "eval code, new Function, errors inside them", mode: .o,
        src: ##"function ev(a){ var b = 1; return eval("a + b") + "|" + (function(){ try { eval("undefinedName") } catch (x) { return x.message + "|" + x.stack.split("\n").length } })() } var nf = new Function("x", "return x.y.z"); function nft(){ try { nf({}) } catch (x) { return x.message + "|" + x.stack } } L(ev(1), nft())"##,
        want: ##"""
2|Can't find variable: undefinedName|5 undefined is not an object (evaluating 'x.y.z')|anonymous@
nft@s.js:1:241
global code@s.js:1:309
"""##),
    JustTierPortCase(group: "Frames", name: "tier -> tier", mode: .r,
        src: ##"""
function g(){ return new Error('x').stack }
function f(){ return g() }
var R = f()
"""##,
        want: ##"""
g@s.js:1:31
f@s.js:2:23
global code@s.js:3:10
"""##),
    JustTierPortCase(group: "Frames", name: "tier recursion", mode: .r,
        src: ##"""
function g(n){ return n ? g(n - 1) : new Error().stack }
function f(){ return g(3) + '' }
var R = f()
"""##,
        want: ##"""
g@s.js:1:47
g@s.js:1:28
g@s.js:1:28
g@s.js:1:28
f@s.js:2:23
global code@s.js:3:10
"""##),
    JustTierPortCase(group: "Frames", name: "tier -> JeffJS -> tier", mode: .r,
        src: ##"""
function h(){ try { return g() } catch (e) { return 'c' } }
function g(){ return new Error().stack }
function f(){ return h() }
var R = f()
"""##,
        want: ##"""
g@s.js:2:31
h@s.js:1:29
f@s.js:3:23
global code@s.js:4:10
"""##),
    JustTierPortCase(group: "Frames", name: "closure on the tier", mode: .r,
        src: ##"""
function f(){ var x = 1; function g(){ return new Error('c' + x).stack } return g() }
var R = f()
"""##,
        want: ##"""
g@s.js:1:56
f@s.js:1:82
global code@s.js:2:10
"""##),
    JustTierPortCase(group: "Frames", name: "thrown from a getter", mode: .r,
        src: ##"""
var o = { get x(){ throw new Error('getter') } };
function f(o){ var a = 1; return o.x + a }
try { f(o) } catch (e) { R = e.stack }
var R
"""##,
        want: ##"""
x@s.js:1:35
f@s.js:2:35
global code@s.js:3:8
"""##),
    JustTierPortCase(group: "Frames", name: "not an object (get_field)", mode: .r,
        src: ##"""
function f(o){ return o.a.b }
try { f({}) } catch (e) { R = e.message + '|' + e.stack + '|' + e.line + ':' + e.column + '|' + e.sourceURL }
var R
"""##,
        want: ##"""
undefined is not an object (evaluating 'o.a.b')|f@s.js:1:26
global code@s.js:2:8|1:26|s.js
"""##),
    JustTierPortCase(group: "Frames", name: "not an object (put_field)", mode: .r,
        src: ##"""
function f(o){ o.a.b = 1 }
try { f({}) } catch (e) { R = e.message + '|' + e.stack }
var R
"""##,
        want: ##"""
undefined is not an object (evaluating 'o.a.b = 1')|f@s.js:1:19
global code@s.js:2:8
"""##),
    JustTierPortCase(group: "Frames", name: "not a function", mode: .r,
        src: ##"""
function f(o){ return o.m(1) }
try { f({}) } catch (e) { R = e.message + '|' + e.stack }
var R
"""##,
        want: ##"""
o.m is not a function. (In 'o.m(1)', 'o.m' is undefined)|f@s.js:1:26
global code@s.js:2:8
"""##),
    JustTierPortCase(group: "Frames", name: "not a constructor", mode: .r,
        src: ##"""
function f(C){ return new C() }
try { f(5) } catch (e) { R = e.message + '|' + e.stack }
var R
"""##,
        want: ##"""
5 is not a constructor (evaluating 'new C()')|f@s.js:1:28
global code@s.js:2:8
"""##),
    JustTierPortCase(group: "Frames", name: "unresolvable name after a call", mode: .r,
        src: ##"""
function g(){}
function f(){ g();
 return nope + 1 }
try { f() } catch (e) { R = e.message + '|' + e.stack }
var R
"""##,
        want: ##"""
Can't find variable: nope|f@s.js:3:13
global code@s.js:4:8
"""##),
    JustTierPortCase(group: "Frames", name: "native frames", mode: .r,
        src: ##"""
function f(){ return [1].map(function g(){ return new Error().stack })[0] }
var R = f()
"""##,
        want: ##"""
g@s.js:1:60
map@[native code]
f@s.js:1:29
global code@s.js:2:10
"""##),
    JustTierPortCase(group: "Frames", name: "error raised by a native", mode: .r,
        src: ##"""
function f(s){ return JSON.parse(s) }
try { f('{') } catch (e) { R = e.stack }
var R
"""##,
        want: ##"""
parse@[native code]
f@s.js:1:33
global code@s.js:2:8
"""##),
    JustTierPortCase(group: "Frames", name: "strict tail call", mode: .r,
        src: ##"""
'use strict';
function g(){ return new Error().stack }
function f(){ return g() }
var R = f()
"""##,
        want: ##"""
g@s.js:2:31
global code@s.js:4:10
"""##),
    JustTierPortCase(group: "Frames", name: "fn.caller", mode: .r,
        src: ##"""
function g(){ return g.caller === f }
function f(){ var r = g(); return r }
var R = String(f())
"""##,
        want: ##"true"##),
    JustTierPortCase(group: "Frames", name: "fn.arguments", mode: .r,
        src: ##"""
function g(){ return g.arguments.length + ':' + f.arguments.length + ':' + f.arguments[0] }
function f(a, b){ return g(1, 2, 3) }
var R = f(7)
"""##,
        want: ##"3:1:7"##),
    JustTierPortCase(group: "Frames+", name: "class constructor and method", mode: .r,
        src: ##"""
class C { constructor(){ this.s = new Error().stack } m(){ return new Error().stack } }
var R = new C().s + '|' + new C().m()
"""##,
        want: ##"""
C@s.js:1:44
global code@s.js:2:14|m@s.js:1:76
global code@s.js:2:36
"""##),
    JustTierPortCase(group: "Frames+", name: "getter and setter frames", mode: .r,
        src: ##"""
var o = { get g(){ return new Error().stack }, set s(v){ this.t = new Error().stack } };
o.s = 1;
var R = o.g + '|' + o.t
"""##,
        want: ##"""
g@s.js:1:36
global code@s.js:3:10|s@s.js:1:76
global code@s.js:2:2
"""##),
    JustTierPortCase(group: "Frames+", name: "generator frame", mode: .r,
        src: ##"""
function* gen(){ yield new Error().stack }
var R = gen().next().value
"""##,
        want: ##"""
gen@s.js:1:33
global code@s.js:2:19
"""##),
    JustTierPortCase(group: "Frames+", name: "bound function", mode: .r,
        src: ##"""
function f(){ return new Error().stack }
var b = f.bind(null);
var R = b()
"""##,
        want: ##"""
f@s.js:1:31
global code@s.js:3:10
"""##),
    JustTierPortCase(group: "Frames+", name: "direct eval frame", mode: .r,
        src: ##"""
function f(){ return eval('new Error().stack') }
var R = f()
"""##,
        want: ##"""
eval code@
eval@[native code]
f@s.js:1:26
global code@s.js:2:10
"""##),
    JustTierPortCase(group: "Frames+", name: "new Function frame", mode: .r,
        src: ##"""
var nf = new Function('return new Error().stack');
var R = nf()
"""##,
        want: ##"""
anonymous@
global code@s.js:2:11
"""##),
    JustTierPortCase(group: "Frames+", name: "arrow frame", mode: .r,
        src: ##"""
var a = () => new Error().stack;
function f(){ return a() }
var R = f()
"""##,
        want: ##"""
a@s.js:1:24
f@s.js:2:23
global code@s.js:3:10
"""##),
    JustTierPortCase(group: "Frames+", name: "call / apply frames", mode: .r,
        src: ##"""
function g(){ return new Error().stack }
function f(){ return g.call(null) + '|' + g.apply(null, []) }
var R = f()
"""##,
        want: ##"""
g@s.js:1:31
f@s.js:2:28
global code@s.js:3:10|g@s.js:1:31
f@s.js:2:50
global code@s.js:3:10
"""##),
    JustTierPortCase(group: "Frames+", name: "thrown non-Error in a nested frame keeps no stack", mode: .r,
        src: ##"""
function g(){ throw 'str' }
function f(){ try { g() } catch (e) { return typeof e + ':' + (e.stack === undefined) } }
var R = f()
"""##,
        want: ##"string:true"##),
    JustTierPortCase(group: "Frames+", name: "fn.caller from global code", mode: .r,
        src: ##"""
function g(){ return g.caller }
var R = String(g())
"""##,
        want: ##"null"##),
    JustTierPortCase(group: "Frames+", name: "fn.arguments after return", mode: .r,
        src: ##"""
function f(a){ return f }
var R = String(f(1).arguments)
"""##,
        want: ##"null"##),
    JustTierPortCase(group: "Frames+", name: "fn.caller of a callee called by a class method", mode: .r,
        src: ##"""
function g(){ return g.caller === null ? 'null' : typeof g.caller }
class K { m(){ return g() } }
var R = new K().m()
"""##,
        want: ##"null"##),
    JustTierPortCase(group: "Frames+", name: "Error line/column in a nested frame", mode: .r,
        src: ##"""
function f(){
  var u;
  return u.p }
try { f() } catch (e) { R = e.line + ':' + e.column + ':' + e.sourceURL }
var R
"""##,
        want: ##"3:11:s.js"##),
    JustTierPortCase(group: "Frames+", name: "stack of an error from Array.prototype.map callback that throws", mode: .r,
        src: ##"""
function f(){ return [1].map(function cb(){ null.q }) }
try { f() } catch (e) { R = e.stack }
var R
"""##,
        want: ##"""
cb@s.js:1:49
map@[native code]
f@s.js:1:29
global code@s.js:2:8
"""##),
    JustTierPortCase(group: "Frames+", name: "stack after await", mode: .o,
        src: ##"""
async function a(){ await null; L(new Error().stack) }
function b(){ return a() }
b()
"""##,
        want: ##"a@s.js:1:44"##),
    JustTierPortCase(group: "Frames+", name: "caller inside an async function after await", mode: .o,
        src: ##"""
function g(){ return g.caller }
async function a(){ await null; L(String(g())) }
a()
"""##,
        want: ##"null"##),
]
