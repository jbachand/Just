// arrows made in a derived constructor before super(): `this` is uninitialized
class B { constructor() { this.b = 1; } }
class D extends B { constructor() { const early = () => { const g = () => this; return g; }; let t; try { t = typeof early()(); } catch (e) { t = e.constructor.name; } super(); this.t = t; this.after = early()().b; } }
var r = ""; for (var k = 0; k < 5; k++) { const d = new D(); r = d.t + "," + d.after; } r
