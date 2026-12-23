// chained assignment to a captured variable (set_var_ref) and compound ops in a closure
function mk() { let a = 1, b = 2; const f = function () { a = b = a + b; return a * 10 + b; }; const g = function () { a += 3; b *= 2; return a + ":" + b; }; return f() + "/" + g() + "/" + f(); }
var r = ""; for (var k = 0; k < 5; k++) r = mk(); r
