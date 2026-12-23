// ISA coverage corpus, sloppy mode: with, direct and indirect eval, delete of bindings and computed keys, arguments
// aliasing, new.target, comparisons and logic as values, array holes, decrements.
var r = [];
var obj = { a: 1, b: 2 };
with (obj) { r.push(a + b); b = 5; }
r.push(obj.b);
var x = 10; eval("var y = x + 1; x = 20;"); r.push(x, y);
var ind = eval; r.push(ind("typeof x"));
function al(a) { arguments[0] = 9; return a; } r.push(al(1));
g1 = 3; r.push(delete g1, typeof g1);
var k = "b"; var o2 = { a: 1, b: 2, c: 3 }; r.push(delete o2[k], Object.keys(o2).join(""));
function NT() { return new.target === NT; } r.push(new NT() instanceof NT, NT());
function cmps(p, q) {
    var lt = p < q, le = p <= q, ge = p >= q, eq = p == q, ne = p != q, sne = p !== q, n = !p, nn = !!q;
    return [lt, le, ge, eq, ne, sne, n, nn].map(Number).join("");
}
r.push(cmps(1, 2), cmps(2, 2), cmps("a", "b"), cmps(0, null));
var d = 5; d--; --d; var pd = d--; r.push(d, pd);
var holes = [1, , 3]; r.push(holes.length, 1 in holes);
var s1 = "" + {}; var s2 = `${[1, 2]}`; r.push(s1, s2);
var arr = [3, 1, 2]; var t = arr[0]; arr[0] = arr[2]; arr[2] = t; r.push(arr.join());
var cnt = 0; for (var q in { m: 1, n: 2 }) cnt += q.length; r.push(cnt);
function fwd() { return Math.max.apply(Math, arguments); } r.push(fwd(4, 9, 2));
var bnd = fwd.bind(null, 1); r.push(bnd(7), fwd.call(null, 3, 8));
function Pt(x) { this.x = x; } Pt.prototype.len = function () { return this.x * 2; };
var pts = []; for (var i = 0; i < 4; i++) pts.push(new Pt(i)); var tot = 0; for (var j = 0; j < pts.length; j++) tot += pts[j].len();
r.push(tot, "abc".charAt(1), "abc".slice(1), [1, 2, 3].indexOf(2));
var ai = 0; for (var z = 10; z > 0; z -= 3) ai = ai * 2 + (z & 1) - (z | 1) + (z ^ 3) + (z << 1) + (z >> 1) + z * 3;
r.push(ai);
print(r.join(","));
r.join(",");
