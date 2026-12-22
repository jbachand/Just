#!/usr/bin/env python3
# just_jsc_modules.py — CORE-22: the multi-file module case table, captured from the REAL jsc.
#
#   python3 -I Scripts/just_jsc_modules.py            regenerate Tests/JustTests/ModuleCases.swift
#   python3 -I Scripts/just_jsc_modules.py check      re-capture and diff against the committed file (exit 1 on drift)
#
# Each case is a set of module files written to a fresh temp dir and run with `jsc -m main.mjs`. Expected output =
# jsc's stdout lines, then "Exception: <first stderr line after 'Exception: '>" when the entry rejected. The engine
# test (ModuleTests.testJscCases) runs the same files through JustContext.evaluateModule with a dictionary loader
# and a `print` global and compares line for line.
#
# `spec` overrides jsc where jsc diverges from ECMA-262 (each one says why); the generator still records jsc's text
# in `jsc` so drift in jsc stays visible.
import os, subprocess, sys, tempfile

JSC = os.environ.get("JSC", "/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc")
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "Tests", "JustTests", "ModuleCases.swift")

def C(name, files, spec=None, note=""):
    return dict(name=name, files=files, spec=spec, note=note)

CASES = [
    # ---- evaluation order ----
    C("order.postorder", {
        "main.mjs": "import './a.mjs'; import './b.mjs'; print('main');",
        "a.mjs": "import './c.mjs'; print('a');",
        "b.mjs": "import './c.mjs'; print('b');",
        "c.mjs": "print('c');"}),
    C("order.sourceOrderOfRequests", {
        "main.mjs": "import {x} from './b.mjs'; import './a.mjs'; export * from './c.mjs'; print('main', x);",
        "a.mjs": "print('a');", "b.mjs": "print('b'); export var x = 1;", "c.mjs": "print('c');"}),
    C("order.onceOnly", {
        "main.mjs": "import './a.mjs'; import './a.mjs'; import {v} from './a.mjs'; print('main', v);",
        "a.mjs": "print('a runs'); export var v = 7;"}),
    C("order.hoistedFunctionBeforeBody", {
        "main.mjs": "import {f} from './a.mjs'; print(f()); export function g(){ return 'g' }",
        "a.mjs": "import {g} from './main.mjs'; export function f(){ return 'f' + g() }",
        }),
    # ---- cycles ----
    C("cycle.basic", {
        "main.mjs": "import {a} from './a.mjs'; print('main', a);",
        "a.mjs": "import {b} from './b.mjs'; print('a sees', typeof b); export var a = 'A'; export function fa(){ return 'fa' }",
        "b.mjs": "import {a, fa} from './a.mjs'; export var b = 'B'; print('b sees', a, fa());"}),
    C("cycle.tdzThroughImport", {
        "main.mjs": "import './a.mjs';",
        "a.mjs": "import {b} from './b.mjs'; export let a = 1; print('a', b);",
        "b.mjs": "import {a} from './a.mjs'; export let b = 2; try { print(a) } catch (e) { print(e.name + ': ' + e.message) }"}),
    C("cycle.selfImport", {
        "main.mjs": "import * as me from './main.mjs'; import {x as y} from './main.mjs'; export var x = 3; print(me.x, y, me.me === undefined);"}),
    C("cycle.threeWay", {
        "main.mjs": "import './a.mjs'; print('main');",
        "a.mjs": "import './b.mjs'; print('a');",
        "b.mjs": "import './c.mjs'; print('b');",
        "c.mjs": "import './a.mjs'; import './main.mjs'; print('c');"}),
    C("cycle.throwInCycle", {
        "main.mjs": "import './a.mjs'; print('main never');",
        "a.mjs": "import './b.mjs'; print('a never');",
        "b.mjs": "import './a.mjs'; print('b runs'); throw new TypeError('in b');"}),
    # ---- live bindings ----
    C("live.counter", {
        "main.mjs": "import {n, inc} from './a.mjs'; print(n); inc(); inc(); print(n);",
        "a.mjs": "export let n = 0; export function inc(){ n++ }"}),
    C("live.renamedReexport", {
        "main.mjs": "import {m, bump} from './b.mjs'; print(m); bump(); print(m);",
        "b.mjs": "export {n as m, inc as bump} from './a.mjs';",
        "a.mjs": "export var n = 10; export function inc(){ n += 5 }"}),
    C("live.defaultExpressionNotLive", {
        "main.mjs": "import d, {v, set} from './a.mjs'; set(9); print(d, v);",
        "a.mjs": "export var v = 1; export default v; export function set(x){ v = x }"}),
    C("live.defaultFunctionNameAndHoist", {
        "main.mjs": "import f from './a.mjs'; import g from './b.mjs'; print(f.name, g.name, f(), g());",
        "a.mjs": "export default function(){ return 1 }",
        "b.mjs": "export default function named(){ return 2 }"}),
    C("live.namespaceSeesUpdates", {
        "main.mjs": "import * as ns from './a.mjs'; print(ns.n); ns.inc(); print(ns.n);",
        "a.mjs": "export let n = 1; export function inc(){ n *= 10 }"}),
    C("live.assignImportThrows", {
        "main.mjs": "import {x} from './a.mjs'; try { x = 2 } catch (e) { print(e.name + ': ' + e.message) } print(x);",
        "a.mjs": "export var x = 1;"}),
    C("live.exportClass", {
        "main.mjs": "import K, {C} from './a.mjs'; print(new C().m(), new K().k, K.name, C.name);",
        "a.mjs": "export class C { m(){ return 'm' } } export default class { constructor(){ this.k = 'k' } }"}),
    # ---- star exports and ambiguity ----
    C("star.merge", {
        "main.mjs": "import * as ns from './s.mjs'; print(Object.keys(ns).join());",
        "s.mjs": "export * from './a.mjs'; export * from './b.mjs'; export var own = 0;",
        "a.mjs": "export var a = 1, both = 1; export default 5;",
        "b.mjs": "export var b = 2, both = 2;"}),
    C("star.ambiguousImportIsSyntaxError", {
        "main.mjs": "import {both} from './s.mjs';",
        "s.mjs": "export * from './a.mjs'; export * from './b.mjs';",
        "a.mjs": "export var both = 1;", "b.mjs": "export var both = 2;"}),
    C("star.sameBindingTwiceIsNotAmbiguous", {
        "main.mjs": "import {x} from './s.mjs'; print(x);",
        "s.mjs": "export * from './a.mjs'; export * from './b.mjs';",
        "a.mjs": "export {x} from './c.mjs';", "b.mjs": "export * from './c.mjs';", "c.mjs": "export var x = 'c';"}),
    C("star.localShadowsStar", {
        "main.mjs": "import {x} from './s.mjs'; print(x);",
        "s.mjs": "export * from './a.mjs'; export var x = 'local';", "a.mjs": "export var x = 'star';"}),
    C("star.missingImport", {
        "main.mjs": "import {nope} from './a.mjs';", "a.mjs": "export var x = 1;"}),
    C("star.missingDefault", {
        "main.mjs": "import d from './s.mjs';", "s.mjs": "export * from './a.mjs';", "a.mjs": "export default 1;"}),
    C("star.indirectMissing", {
        "main.mjs": "import './a.mjs';", "a.mjs": "export {q} from './b.mjs';", "b.mjs": "export var x = 1;"}),
    C("star.indirectAmbiguous", {
        "main.mjs": "import './r.mjs';", "r.mjs": "export {both as y} from './s.mjs';",
        "s.mjs": "export * from './a.mjs'; export * from './b.mjs';",
        "a.mjs": "export var both = 1;", "b.mjs": "export var both = 2;"}),
    C("star.circularIndirect", {
        "main.mjs": "import {a} from './c1.mjs';", "c1.mjs": "export {a} from './c2.mjs';", "c2.mjs": "export {a} from './c1.mjs';"}),
    C("star.exportStarAs", {
        "main.mjs": "import {ns} from './r.mjs'; import * as direct from './a.mjs'; print(ns === direct, ns.a, Object.keys(ns).join());",
        "r.mjs": "export * as ns from './a.mjs';", "a.mjs": "export var a = 1; export default 2;"}),
    C("star.ambiguousHiddenFromNamespace", {
        "main.mjs": "import * as ns from './s.mjs'; print(Object.keys(ns).join(), 'both' in ns, ns.both);",
        "s.mjs": "export * from './a.mjs'; export * from './b.mjs';",
        "a.mjs": "export var both = 1, a = 1;", "b.mjs": "export var both = 2, b = 2;"}),
    # ---- namespace objects ----
    C("ns.shape", {
        "main.mjs": "import * as ns from './a.mjs';\n"
                    "print(Object.prototype.toString.call(ns), Object.getPrototypeOf(ns), Object.isExtensible(ns), Object.isFrozen(ns), Object.isSealed(ns));\n"
                    "print(Reflect.ownKeys(ns).map(String).join());\n"
                    "print(JSON.stringify(Object.getOwnPropertyDescriptor(ns, 'b')));\n"
                    "print(JSON.stringify(Object.getOwnPropertyDescriptor(ns, Symbol.toStringTag)));\n"
                    "print('then' in ns, 'b' in ns, Symbol.toStringTag in ns, ns.nope, typeof ns.f);",
        "a.mjs": "export var b = 1, a = 2; export let z = 3; export function f(){} export default 9; export var $ = 0, _ = 1, B = 2;"}),
    C("ns.writesAndDeletes", {
        "main.mjs": "import * as ns from './a.mjs';\n"
                    "function t(f){ try { print(f()) } catch (e) { print(e.name + ': ' + e.message) } }\n"
                    "t(() => { ns.b = 2 }); t(() => { ns.zz = 2 }); t(() => delete ns.b); t(() => delete ns.zz);\n"
                    "t(() => Reflect.set(ns, 'b', 1)); t(() => Reflect.deleteProperty(ns, 'b'));\n"
                    "t(() => delete ns[Symbol.toStringTag]);\n"
                    "t(() => Object.defineProperty(ns, 'b', {value: 5}));\n"
                    "t(() => Reflect.defineProperty(ns, 'b', {value: 1}));\n"
                    "t(() => Reflect.defineProperty(ns, 'b', {value: 1, writable: true, enumerable: true, configurable: false}));\n"
                    "t(() => Reflect.defineProperty(ns, 'b', {configurable: true}));\n"
                    "t(() => Reflect.defineProperty(ns, 'b', {enumerable: false}));\n"
                    "t(() => Reflect.defineProperty(ns, 'b', {writable: false}));\n"
                    "t(() => Reflect.defineProperty(ns, 'b', {get(){}}));\n"
                    "t(() => Reflect.defineProperty(ns, 'q', {value: 1}));\n"
                    "t(() => Reflect.setPrototypeOf(ns, {})); t(() => Reflect.setPrototypeOf(ns, null)); t(() => Reflect.preventExtensions(ns));\n"
                    "t(() => Object.setPrototypeOf(ns, {}));\n"
                    "t(() => ns.b);",
        "a.mjs": "export var b = 1;"}),
    C("ns.tdz", {
        "main.mjs": "import './b.mjs';",
        "a.mjs": "import * as ns from './b.mjs';\n"
                 "function t(f){ try { print(f()) } catch (e) { print(e.name + ': ' + e.message) } }\n"
                 "t(() => ns.late); t(() => Object.keys(ns)); t(() => 'late' in ns); t(() => Reflect.ownKeys(ns).length);\n"
                 "t(() => Object.getOwnPropertyDescriptor(ns, 'late')); t(() => Reflect.defineProperty(ns, 'late', {value: 1}));\n"
                 "t(() => delete ns.late); t(() => ns.early);",
        "b.mjs": "import './a.mjs'; export let late = 2; export var early;"}),
    C("ns.forInAndKeys", {
        "main.mjs": "import * as ns from './a.mjs'; var k = []; for (var p in ns) k.push(p); print(k.join()); print(Object.entries(ns).join(';')); print(JSON.stringify(ns));",
        "a.mjs": "export var z = 1, a = 2, m = 3;"}),
    C("ns.identity", {
        "main.mjs": "import * as a1 from './a.mjs'; import * as a2 from './a.mjs'; import {me} from './a.mjs'; print(a1 === a2, a1 === me);",
        "a.mjs": "import * as self from './a.mjs'; export {self as me};"}),
    # ---- top-level await ----
    C("tla.siblingOrder", {
        "main.mjs": "import './a.mjs'; import './b.mjs'; print('main');",
        "a.mjs": "print('a1'); await 0; print('a2');",
        "b.mjs": "print('b');"},
      spec='a1\nb\na2\nmain',
      note="jsc runs an async module's siblings after it settles; ES 16.2.1.5.3.1 executes a sync sibling at once (node 22 + qjs agree)"),
    C("tla.asyncDepDelaysParent", {
        "main.mjs": "import './p.mjs'; print('main');",
        "p.mjs": "import './a.mjs'; import './s.mjs'; print('p');",
        "a.mjs": "print('a start'); await null; print('a mid'); await null; print('a end');",
        "s.mjs": "print('s');"},
      spec='a start\ns\na mid\na end\np\nmain',
      note="jsc runs an async module's siblings after it settles; ES 16.2.1.5.3.1 executes a sync sibling at once (node 22 + qjs agree)"),
    C("tla.interleaveWithMicrotasks", {
        "main.mjs": "import './a.mjs'; import './b.mjs'; print('main');",
        "a.mjs": "Promise.resolve().then(() => print('tick1')).then(() => print('tick2')).then(() => print('tick3')); print('a'); await 1; print('a after');",
        "b.mjs": "print('b'); await 1; print('b after');"},
      spec='a\nb\ntick1\na after\nb after\ntick2\nmain\ntick3',
      note="jsc runs an async module's siblings after it settles; ES 16.2.1.5.3.1 executes a sync sibling at once (node 22 + qjs agree)"),
    C("tla.rejectionPropagates", {
        "main.mjs": "import './a.mjs'; print('never');",
        "a.mjs": "import './b.mjs'; print('a never');",
        "b.mjs": "print('b'); await 0; throw new RangeError('late');"}),
    C("tla.cycleWithAwait", {
        "main.mjs": "import './a.mjs'; print('main');",
        "a.mjs": "import './b.mjs'; print('a'); await 0; print('a done');",
        "b.mjs": "import './a.mjs'; print('b'); await 0; print('b done');"}),
    C("tla.sharedAsyncDep", {
        "main.mjs": "import './x.mjs'; import './y.mjs'; print('main');",
        "x.mjs": "import './d.mjs'; print('x');",
        "y.mjs": "import './d.mjs'; print('y');",
        "d.mjs": "print('d'); await 0; print('d done');"}),
    C("tla.syncAfterAsync", {
        "main.mjs": "import './a.mjs'; import './b.mjs'; import './c.mjs'; print('main');",
        "a.mjs": "print('a'); await 0; print('a2');",
        "b.mjs": "print('b');",
        "c.mjs": "import './a.mjs'; print('c');"},
      spec='a\nb\na2\nc\nmain',
      note="jsc runs an async module's siblings after it settles; ES 16.2.1.5.3.1 executes a sync sibling at once (node 22 + qjs agree)"),
    C("tla.forAwait", {
        "main.mjs": "async function* g(){ yield 1; yield 2 } var s = 0; for await (var x of g()) s += x; print('sum', s);"}),
    C("tla.valueBeforeAwait", {
        "main.mjs": "import {v} from './a.mjs'; print(v);",
        "a.mjs": "export let v = 'early'; await 0; v = 'late';"}),
    # ---- import() ----
    C("dyn.basic", {
        "main.mjs": "var ns = await import('./a.mjs'); print(ns.x, Object.keys(ns).join());",
        "a.mjs": "export var x = 1; export default 2;"}),
    C("dyn.cachedIdentity", {
        "main.mjs": "import * as st from './a.mjs'; var n1 = await import('./a.mjs'); var n2 = await import('./a.mjs'); print(n1 === n2, n1 === st);",
        "a.mjs": "print('a evaluated once'); export var x = 1;"}),
    C("dyn.fromScriptFunction", {
        "main.mjs": "function load(){ return import('./a.mjs') } load().then(ns => print('loaded', ns.v));",
        "a.mjs": "export var v = 'v';"}),
    C("dyn.parseError", {
        "main.mjs": "try { await import('./bad.mjs') } catch (e) { print(e.name, e instanceof SyntaxError) }",
        "bad.mjs": "var = 1;"}),
    C("dyn.linkError", {
        "main.mjs": "try { await import('./a.mjs') } catch (e) { print(e.name + ': ' + e.message) }",
        "a.mjs": "import {nope} from './b.mjs';", "b.mjs": "export var x = 1;"}),
    C("dyn.symbolSpecifier", {
        "main.mjs": "try { await import(Symbol()) } catch (e) { print(e.name + ': ' + e.message) }"}),
    C("dyn.toStringSpecifier", {
        "main.mjs": "var ns = await import({ toString(){ print('toString'); return './a.mjs' } }); print(ns.x);",
        "a.mjs": "export var x = 'via toString';"}),
    C("dyn.optionsNotObject", {
        "main.mjs": "try { await import('./a.mjs', 5) } catch (e) { print(e.name + ': ' + e.message) }\n"
                    "try { await import('./a.mjs', {with: 5}) } catch (e) { print(e.name + ': ' + e.message) }\n"
                    "try { await import('./a.mjs', {with: {type: 1}}) } catch (e) { print(e.name + ': ' + e.message) }\n"
                    "try { await import('./a.mjs', {with: {foo: 'bar'}}) } catch (e) { print(e.name + ': ' + e.message) }\n"
                    "var ns = await import('./a.mjs', undefined); print(ns.x);\n"
                    "ns = await import('./a.mjs', {}); print(ns.x);\n"
                    "ns = await import('./a.mjs', {with: undefined}); print(ns.x);",
        "a.mjs": "export var x = 1;"}),
    C("dyn.returnsPromiseSync", {
        "main.mjs": "var p = import('./a.mjs'); print(p instanceof Promise); print('sync'); await p; print('after');",
        "a.mjs": "print('a evaluated');"}),
    C("dyn.evaluationErrorRethrown", {
        "main.mjs": "var e1, e2, e3;\n"
                    "try { await import('./thr.mjs') } catch (e) { e1 = e; print('1', e.message) }\n"
                    "try { await import('./dep.mjs'); print('2 ok') } catch (e) { e2 = e; print('2', e.message) }\n"
                    "try { await import('./thr.mjs'); print('3 ok') } catch (e) { e3 = e; print('3', e.message) }\n"
                    "print(e1 === e2, e1 === e3);",
        "thr.mjs": "print('thr runs'); export var x = 1; throw new Error('boom');",
        "dep.mjs": "import {x} from './thr.mjs'; print('dep ran', x);"},
      spec="thr runs\n1 boom\n2 boom\n3 boom\ntrue true",
      note="jsc does not keep [[EvaluationError]] (re-import resolves); ES 16.2.1.5.3 rethrows the same error"),
    C("dyn.thenExportCalled", {
        "main.mjs": "import('./th.mjs').then(v => print('got', typeof v, v === 5), e => print('rej', e));",
        "th.mjs": "export function then(r){ print('then called'); r(5) }"},
      spec="then called\ngot number true",
      note="jsc resolves without the thenable job; ES ContinueDynamicImport resolves with the namespace (Get 'then')"),
    C("dyn.importMeta", {
        "main.mjs": "print(typeof import.meta, Object.getPrototypeOf(import.meta), import.meta === import.meta);\n"
                    "import {m} from './a.mjs'; print(m === import.meta, m.url === import.meta.url, typeof import.meta.url);\n"
                    "function inner(){ return import.meta } print(inner() === import.meta);",
        "a.mjs": "export var m = import.meta;"}),
    C("dyn.thisIsUndefined", {
        "main.mjs": "print(this === undefined, (() => this)() === undefined, typeof globalThis);"}),
    C("dyn.strictMode", {
        "main.mjs": "try { undeclared = 1 } catch (e) { print(e.name) } print((function(){ return this })() === undefined);"}),
]

def run_case(c):
    with tempfile.TemporaryDirectory() as d:
        for name, text in c["files"].items():
            with open(os.path.join(d, name), "w") as f: f.write(text)
        p = subprocess.run([JSC, "-m", "main.mjs"], cwd=d, capture_output=True, text=True,
                           env=dict(os.environ, JSC_useJIT="false"), timeout=30)
        lines = [l for l in p.stdout.splitlines() if "@/" not in l]
        for l in p.stderr.splitlines():
            if l.startswith("Exception: ") and "@/" not in l:
                lines.append(l); break
        return "\n".join(lines)

def lit(s):
    return '"' + "".join({"\\": "\\\\", "\"": "\\\"", "\n": "\\n", "\r": "\\r", "\t": "\\t"}.get(ch, ch) for ch in s) + '"'

def gen():
    out = ["// ModuleCases.swift — GENERATED by Scripts/just_jsc_modules.py from the real jsc (`jsc -m main.mjs`). Do not edit.",
           "// Regenerate: python3 -I Scripts/just_jsc_modules.py   Verify no drift: python3 -I Scripts/just_jsc_modules.py check",
           "// Row = (name, files, expected, jsc, note): expected = jsc's output unless `note` names a spec divergence of jsc.",
           "",
           "nonisolated let jscModuleCases: [(name: String, files: [String: String], expected: String, jsc: String, note: String)] = ["]
    for c in CASES:
        got = run_case(c)
        exp = c["spec"] if c["spec"] is not None else got
        files = ", ".join("%s: %s" % (lit(k), lit(v)) for k, v in sorted(c["files"].items()))
        out.append("    (%s, [%s],\n     %s,\n     %s, %s)," % (lit(c["name"]), files, lit(exp), lit(got), lit(c["note"])))
    out.append("]")
    return "\n".join(out) + "\n"

if __name__ == "__main__":
    text = gen()
    if len(sys.argv) > 1 and sys.argv[1] == "check":
        cur = open(OUT).read()
        if cur != text:
            sys.stderr.write("just_jsc_modules: DRIFT against the installed jsc\n"); sys.exit(1)
        print("just_jsc_modules: no drift (%d cases)" % len(CASES))
    else:
        open(OUT, "w").write(text)
        sys.stderr.write("wrote %s (%d cases)\n" % (OUT, len(CASES)))
