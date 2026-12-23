// exceptions thrown while closures are open: the frames unwind, the closures keep the last values
var S = []; function keep(f) { S[S.length] = f; } function at(i) { return S[i]; }
function thrower(n) { let v = n; keep(function () { return v; }); v = v + 1; keep(function () { v = v * 2; return v; }); if (n > 0) { null.x; } return v; }
function nested(n) { let w = n; keep(function () { return w; }); w = w + 100; thrower(n); return w; }
function loopThrow(n) { for (let i = 0; i < 5; i++) { keep(() => i); if (i === n) { undefined.y; } } }
function run(k) { S = []; let r = ""; try { nested(k + 1); } catch (e) { r = r + e.constructor.name; } try { loopThrow(2); } catch (e) { r = r + e.constructor.name; } for (let j = 0; j < S.length; j++) { r = r + "," + at(j)(); } return r; }
var r = ""; for (var k = 0; k < 5; k++) r = r + run(k) + ";"; r
