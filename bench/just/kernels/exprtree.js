function f(){ let s=0, t=1; for(let i=0;i<3000;i++){ s = (s + i*3 - (i>>1) + (t & 7)) | 0; t = t + s & 1023; } return s + t; }
