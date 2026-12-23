// arrow `this`: methods, nested arrows, sloppy / strict / primitive this
function Obj(v) { this.v = v; }
Obj.prototype.get = function () { const f = () => this.v; return f(); };
Obj.prototype.nested = function () { const f = () => { const g = () => this.v * 2; return g(); }; return f(); };
Obj.prototype.later = function () { return () => this.v + 1; };
Obj.prototype.arrowArg = function (x) { return (y) => this.v + x + y; };
function sloppyThis() { const f = () => this; return f() === globalThis; }
function strictThis() { "use strict"; const f = () => this; return f(); }
function primThis() { const f = () => typeof this; const g = () => this; return f() + (g() === g()); }
function strictPrim() { "use strict"; const f = () => typeof this; return f(); }
function callArrow(f) { return f.call(42); }
function run() { const o = new Obj(7); const l = o.later(); o.v = 9; return o.get() + "," + o.nested() + "," + l() + "," + o.arrowArg(1)(2) + "," + sloppyThis() + "," + strictThis() + "," + primThis.call(5) + "," + primThis.call("s") + "," + strictPrim.call(5) + "," + callArrow(o.later()); }
var r = ""; for (var k = 0; k < 5; k++) r = run(); r
