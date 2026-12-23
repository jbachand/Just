// counters from closure factories
function makeCounter(start) { let n = start; return function () { n = n + 1; return n; }; }
function run() { const a = makeCounter(0), b = makeCounter(100); let s = 0; for (let i = 0; i < 50; i++) { s = s + a() + b(); } return s + ":" + a() + ":" + b(); }
var r = ""; for (var k = 0; k < 5; k++) r = run(); r
