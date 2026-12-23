// closures outliving their frame; a setter and a getter share one binding
var G, Sx;
function outer(a, b) { let local = a * b; function get() { return local + a; } function set(v) { local = v; } G = get; Sx = set; return local; }
function run() { outer(3, 4); const g = G, s = Sx; outer(5, 6); const g2 = G; const v1 = g(); s(100); return v1 + "," + g() + "," + g2(); }
var r = ""; for (var k = 0; k < 5; k++) r = run(); r
