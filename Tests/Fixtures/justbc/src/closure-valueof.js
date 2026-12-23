// a captured local written by valueOf in the middle of an expression; compare slow paths
function run() { let a = 1; const o = { valueOf: function () { a = 100; return 2; } }; const b = 3; const r1 = a + (o * b); let c = 5; const p = { valueOf: function () { c = 50; return 1; } }; c = c + 1; const r2 = c; return r1 + "," + r2 + "," + (p + c) + "," + c; }
function inc() { let n = 0; const q = { valueOf: function () { n = n + 1; return 10; } }; let x = q; x++; return x + "," + n; }
function cmp(x) { return (x < "3" ? 1 : 0) + (x == "2" ? 10 : 0) + (x >= "1" ? 100 : 0); }
var r = ""; for (var k = 0; k < 5; k++) r = run() + ":" + inc() + ":" + cmp(k); r
