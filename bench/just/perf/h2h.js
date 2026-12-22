// TEST-13: the JS-level workloads of Tests/JeffJSTests/JeffJSPerfTests.swift (runAll's eval benchmarks + the
// JSC head-to-head list) in bench/realworld.js's format: name <TAB> ms <TAB> result, one warm-up then REP timed
// runs (mean). Results must agree between engines (bench/just/perf.sh checks them against jsc). Works under just and jsc.
// GC rows use __gc() when the shell has it (just, jeffjs-cli); jsc prints "nogc" for them.
var LOG = [];
function out(s) { LOG.push(s); if (typeof console !== "undefined" && console.log) console.log(s); else print(s); }
function now() { return (typeof performance !== "undefined" && performance.now) ? performance.now() : Date.now(); }
// REP timed runs per row, mean reported: these workloads are sub-millisecond and Just's performance.now() is
// floored to whole milliseconds (WebKit's coarsening, DOM/Performance.swift).
var REP = 50;
function bench(name, fn) {
  var r;
  try { fn(); var t = now(); for (var q = 0; q < REP; q++) r = fn(); var dt = (now() - t) / REP; out(name + "\t" + dt.toFixed(2) + "\t" + String(r).slice(0, 40)); }
  catch (e) { out(name + "\tERR\t" + String(e).slice(0, 70)); }
}
var asyncQueue = [];
function benchAsync(name, fn) { asyncQueue.push([name, fn]); }

// ---- runAll (eval benchmarks) --------------------------------------------
bench("inline-cache-50Kx4", function () { var obj2 = { a: 1, b: 2, c: 3, d: 4 }; var s = 0; for (var i = 0; i < 50000; i++) s += obj2.a + obj2.b + obj2.c + obj2.d; return s; });
bench("arithmetic-100K", function () { var sum = 0; for (var i = 0; i < 100000; i++) sum += i * 2 + 1; return sum; });
bench("json-parse-100", function () { var json = '{"users":['; for (var i = 0; i < 100; i++) { if (i > 0) json += ','; json += '{"id":' + i + ',"name":"user' + i + '","active":true}'; } json += ']}'; return JSON.parse(json).users.length; });
bench("array-push-50K", function () { var arr = []; for (var i = 0; i < 50000; i++) arr.push(i); return arr.length; });
bench("gc-5K", function () { var arr = []; for (var i = 0; i < 5000; i++) arr.push({ value: i, next: arr[i - 1] || null }); if (typeof __gc !== "function") return "nogc"; __gc(); return arr.length + "/" + arr[4999].next.value; });
bench("gc-20K", function () { var arr = []; for (var i = 0; i < 20000; i++) arr.push({ v: i, ref: arr[Math.max(0, i - 1)] }); if (typeof __gc !== "function") return "nogc"; __gc(); return arr.length + "/" + arr[19999].ref.v; });
bench("regex-global-40KB", function () { var s = ""; for (var i = 0; i < 2000; i++) s += "hello world foo bar "; var m = s.match(/foo/g); return m ? m.length : 0; });
bench("regex-charclass", function () { var s = ""; for (var i = 0; i < 2000; i++) s += "abc123def456 "; var m = s.match(/[a-z]+\d+/g); return m ? m.length : 0; });

// ---- head-to-head --------------------------------------------------------
bench("string-concat-5K", function () { var s = ""; for (var i = 0; i < 5000; i++) s += "x"; return s.length; });
bench("function-call-50K", function () { function add(a, b) { return a + b; } var s = 0; for (var i = 0; i < 50000; i++) s = add(s, 1); return s; });
bench("object-create-10K", function () { var arr = []; for (var i = 0; i < 10000; i++) arr.push({ x: i, y: i * 2, z: "hello" }); return arr.length; });
bench("json-parse-stringify", function () { var json = '{"users":['; for (var i = 0; i < 50; i++) { if (i > 0) json += ','; json += '{"id":' + i + ',"name":"user' + i + '"}'; } json += ']}'; return JSON.stringify(JSON.parse(json)).length; });
bench("fibonacci-25", function () { function fib(n) { return n <= 1 ? n : fib(n - 1) + fib(n - 2); } return fib(25); });
bench("closures-10K", function () { function make(x) { return function () { return x + 1; }; } var s = 0; for (var i = 0; i < 10000; i++) s += make(i)(); return s; });
bench("regex-digits-10KB", function () { var s = ""; for (var i = 0; i < 500; i++) s += "abc123def456 "; var m = s.match(/\d+/g); return m ? m.length : 0; });
bench("async-no-await-10K", function () { async function f(x) { return x + 1; } var n = 0; for (var i = 0; i < 10000; i++) { f(i); n++; } return n; });
benchAsync("promise-chain-5K", function () { var p = Promise.resolve(0); for (var i = 0; i < 5000; i++) p = p.then(function (v) { return v + 1; }); return p; });
benchAsync("async-await-5K", function () { async function step(x) { return x + 1; } async function run() { var s = 0; for (var i = 0; i < 5000; i++) s = await step(s); return s; } return run(); });

// Async rows: warm-up then REP timed runs, each awaited, in order (the time includes the microtask drain).
(function next(i) {
  if (i >= asyncQueue.length) { out("done " + LOG.length + " kernels"); return; }
  var name = asyncQueue[i][0], fn = asyncQueue[i][1];
  fn().then(function () { var t = now(), q = 0; function more(r) { return ++q < REP ? fn().then(more) : r; } return fn().then(more).then(function (r) { out(name + "\t" + ((now() - t) / REP).toFixed(2) + "\t" + String(r).slice(0, 40)); }); })
    .catch(function (e) { out(name + "\tERR\t" + String(e).slice(0, 70)); })
    .then(function () { next(i + 1); });
})(0);
