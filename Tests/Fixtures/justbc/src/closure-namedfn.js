// named function expressions (their own name binding) and deep tier → tier recursion
function run() { const fact = function factorial(n) { return n <= 1 ? 1 : n * factorial(n - 1); }; const g = function self() { return self === g; }; return fact(10) + "," + g(); }
function deep() { function r(n) { var a = n, b = n * 2; return n === 0 ? 0 : a + b - n * 2 + r(n - 1); } return r(3000); }
function tooDeep() { function r(n) { return n === 0 ? 0 : 1 + r(n - 1); } try { return r(1e6); } catch (e) { return e.constructor.name; } }
var r = ""; for (var k = 0; k < 3; k++) r = run() + ":" + deep() + ":" + tooDeep(); r
