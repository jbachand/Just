// a closure that writes a captured local while the frame is still running
function run() { let count = 0; const inc = function () { count = count + 1; }; for (let i = 0; i < 10; i++) { inc(); } let before = count; inc(); return before + "," + count; }
function run2(n) { let total = n; const add = function (k) { total = total + k; return total; }; let t = add(1) + add(2); return t + ":" + total; }
function run3() { let s = "a"; const app = function (x) { s = s + x; }; app("b"); s = s + "c"; app("d"); return s; }
var r = ""; for (var k = 0; k < 5; k++) r = run() + "|" + run2(k) + "|" + run3(); r
