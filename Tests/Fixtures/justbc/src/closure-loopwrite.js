// closures in a loop body that write the per-iteration binding, and the body writes it after
var S = []; function keep(f) { S[S.length] = f; } function at(i) { return S[i]; }
function make() { for (let i = 0; i < 6; i++) { let x = i; keep(function () { x = x + 10; return x; }); x = x + 1; } }
function make3() { let shared = 0; for (let i = 0; i < 3; i++) { keep(function () { shared = shared + i; return shared; }); } shared = 100; }
function run() { S = []; make(); make3(); let s = ""; for (let j = 0; j < 9; j++) { s = s + at(j)() + "/" + at(j)() + " "; } return s; }
var r = ""; for (var k = 0; k < 5; k++) r = run(); r
