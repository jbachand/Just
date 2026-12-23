function f(){ const a=[]; for(let i=0;i<3000;i++){ a.push(i); } let s=0; for(let i=0;i<a.length;i++){ s=(s+a[i])|0; } return s; }
