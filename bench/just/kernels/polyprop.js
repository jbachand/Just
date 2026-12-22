function g(o){ return o.a + o.b; }
function f(){ const p={a:1,b:2}, q={z:0,a:1,b:2}, r={y:0,z:0,a:1,b:2}; let s=0; for(let i=0;i<3000;i++){ const m=i%3; s+=g(m==0?p:m==1?q:r); } return s; }
