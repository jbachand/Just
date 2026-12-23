// hoisted inner function declarations
function run(n) { return inner(n) + inner2(); function inner(k) { return k * 2 + n; } function inner2() { return typeof inner; } }
var r = ""; for (var k = 0; k < 5; k++) r = r + run(k); r
