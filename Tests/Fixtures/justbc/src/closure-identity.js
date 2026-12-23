// function identity, name, length, prototype
var A, B, C;
function make() { const f = function named(a, b) { return 1; }; const g = () => 2; const h = function () { return 3; }; A = f; B = g; C = h; return f; }
function run() { const f1 = make(); const g1 = B, h1 = C; const f2 = make(); return (f1 === f1) + "," + (f1 === A) + "," + (f1 === f2) + "," + f1.name + "," + g1.name + "," + h1.name + "," + f1.length + "," + typeof g1.prototype + "," + typeof f1.prototype + "," + (f1.prototype.constructor === f1) + "," + (f1.prototype === f2.prototype); }
var r = ""; for (var k = 0; k < 5; k++) r = run(); r
