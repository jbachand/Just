// a tier function's slow path (a getter) re-enters the tier, which creates and closes closures, then throws
var S = []; function keep(f) { S[S.length] = f; } function at(i) { return S[i]; }
function inner(n) { let q = n * 3; keep(() => q); q = q + 1; if (n === 4) { undefined.z; } return q; }
var obj = Object.defineProperty({}, "p", { get: function () { return inner(this.n); } });
function outer(n) { let w = n; keep(function () { return w; }); obj.n = n; const v = obj.p; w = w + v; return w; }
function run() { S = []; let r = ""; for (let i = 1; i < 6; i++) { try { r = r + outer(i) + " "; } catch (e) { r = r + e.constructor.name + " "; } } for (let j = 0; j < S.length; j++) { r = r + at(j)() + ","; } return r; }
var r = ""; for (var k = 0; k < 3; k++) r = run(); r
