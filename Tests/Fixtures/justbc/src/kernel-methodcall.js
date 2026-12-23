function P(){ this.v=0; }
P.prototype.inc = function(n){ this.v+=n; return this.v; };
function f(){ const p=new P(); for(let i=0;i<3000;i++){ p.inc(i&7); } return p.v; }
