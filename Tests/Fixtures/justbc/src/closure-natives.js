// closures passed to natives (forEach / map / sort) that read and write the frame's locals while it runs
var A = [3, 1, 2];
function sumEach() { let s = 0; A.forEach(function (x) { s = s + x; }); return s; }
function mapped(k) { const m = A.map((x) => x * k); return m.join("-"); }
function sorted() { let calls = 0; const c = A.slice().sort(function (a, b) { calls = calls + 1; return a - b; }); return c.join("") + "#" + (calls > 0); }
var r = ""; for (var k = 0; k < 5; k++) r = sumEach() + ":" + mapped(k) + ":" + sorted(); r
