// closures capturing arguments (fewer and more arguments than parameters; a parameter written after capture)
function adder(x) { return function (y) { x = x + y; return x; }; }
function argsMany(a, b, c) { const f = function () { return a + b + c; }; a = 10; return f; }
function fewer(a, b, c) { return function () { return "" + a + b + c; }; }
function objArg(o) { const f = function () { return o.v; }; o = { v: 2 }; return f; }
function run() { const f = adder(1); f(2); f(3); return f(4) + ":" + argsMany(1, 2, 3)() + ":" + fewer(1)() + ":" + fewer(1, 2, 3, 4)() + ":" + objArg({ v: 1 })(); }
var r = ""; for (var k = 0; k < 5; k++) r = run(); r
