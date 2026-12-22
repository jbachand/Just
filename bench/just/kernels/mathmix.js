function f(){ let s=0; for(let i=0;i<3000;i++){ s+=Math.floor(i/3)+Math.max(i,1500)+Math.sqrt(i)|0; } return s; }
