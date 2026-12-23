// generators and async functions created on the tier capture its locals; resumed after the frame returned
function mk(n) { let base = n; function* g() { yield base; base = base + 1; yield base; } const it = g(); base = base * 10; return it; }
function mkAsync(n) { let v = n; const f = async function () { return v + 1; }; v = v + 100; return f; }
function run() { const it = mk(2); const a = it.next().value; const b = it.next().value; return a + "," + b; }
var out = ""; mkAsync(1)().then(function (x) { out = out + "async" + x; });
var r = ""; for (var k = 0; k < 5; k++) r = run(); r + "|" + (mkAsync(1)() instanceof Promise)
