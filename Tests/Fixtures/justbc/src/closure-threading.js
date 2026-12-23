// captures threaded through an intermediate function
function a(x) { let y = x + 1; return function b(z) { return function c(w) { y = y + w; return x + y + z + w; }; }; }
function run() { const c1 = a(1)(2); const s1 = c1(3); const s2 = c1(4); const c2 = a(10)(20); return s1 + "," + s2 + "," + c2(1) + "," + c1(0); }
var r = ""; for (var k = 0; k < 5; k++) r = run(); r
