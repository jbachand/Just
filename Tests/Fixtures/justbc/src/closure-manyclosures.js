function f() { let s = 0; for (let i = 0; i < 3000; i++) { const h = function (x) { return x + i; }; s = (s + h(1)) | 0; } return s; }
var r = 0; for (var k = 0; k < 20; k++) r = f(); r
