// per-iteration let capture: closures made in a loop body, called after the loop
var S = []; function keep(f) { S[S.length] = f; } function at(i) { return S[i]; }
function make(n) { for (let i = 0; i < n; i++) { keep(function () { return i * 2; }); } }
function make2(n) { for (let i = 0, j = 10; i < n; i++, j--) { const k = i + j; keep(() => i + ":" + j + ":" + k); } }
function sum(from, n) { let s = ""; for (let j = from; j < from + n; j++) { s = s + at(j)() + ","; } return s; }
function run() { S = []; make(10); make2(4); return sum(0, 10) + sum(10, 4); }
var r = ""; for (var k = 0; k < 5; k++) r = run(); r
