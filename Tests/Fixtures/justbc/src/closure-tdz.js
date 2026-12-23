// a closure reading a let before its initialization (TDZ)
function early() { const f = function () { return later; }; let r = f; let later = 5; return f(); }
function tdz() { const f = function () { return later; }; let later = f; return typeof f(); }
function bad() { const f = () => later; f(); let later = 1; }
function run() { let r = early() + "," + tdz(); try { bad(); } catch (e) { r = r + "," + e.constructor.name; } return r; }
var r = ""; for (var k = 0; k < 5; k++) r = run(); r
