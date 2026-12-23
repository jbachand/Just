// recursion with closures
function rec(n) { if (n === 0) { return function () { return 0; }; } const inner = rec(n - 1); let mine = n; return function () { return mine + inner(); }; }
function fibc(n) { const f = function (k) { return k < 2 ? k : f(k - 1) + f(k - 2); }; return f(n); }
function deep(n, acc) { const g = () => acc + n; if (n === 0) { return g(); } return deep(n - 1, g); }
var r = ""; for (var k = 0; k < 5; k++) r = rec(20)() + ":" + fibc(15) + ":" + deep(3, function () { return 1; }).toString().length; r
