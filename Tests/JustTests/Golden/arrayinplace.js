// PERF-ARRAY-INPLACE (Builtins/ArrayIterateCallback.swift): forEach / map / filter / some / every / find* with a
// bytecode callback restart the callback's frame inside the VM. Each line is one probe over all nine methods; the
// expected text is the system jsc's: jsc -e "print(load('arrayinplace.js'))" > arrayinplace.jsc.txt
var out = [];
function t(name, fn) { var r; try { r = fn(); } catch (e) { r = 'THROW ' + e; } out.push(name + '=' + (typeof r === 'string' ? r : JSON.stringify(r))); }
var names = ['forEach', 'map', 'filter', 'some', 'every', 'find', 'findIndex', 'findLast', 'findLastIndex'];
function each(fn) { return names.map(function (n) { var r; try { r = fn(n); } catch (e) { r = 'THROW ' + e; } return n + ':' + JSON.stringify(r); }).join(' '); }
// 1. plain dense arrays: results and the arguments each callback sees
t('basic', function () { return each(function (n) { var a = [5, 6, 7, 8], log = []; var r = a[n](function (v, i, arr) { log.push(v, i, arr === a, arguments.length); return v === 7; }); return [r, log.join('')]; }); });
t('truthy', function () { return each(function (n) { var k = 0, vals = [0, '', null, NaN, 'x', {}, 1n, 0n, -0, 2.5, [], void 0]; var r = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12][n](function () { return vals[k++]; }); return n === 'map' ? r.map(String).join() : r; }); });
// 2. the receiver changes under the iteration
t('shrink', function () { return each(function (n) { var a = [1, 2, 3, 4, 5, 6], log = []; var r = a[n](function (v, i) { log.push(i + ':' + v); if (i === 2) a.length = 3; return false; }); return [r, log.join()]; }); });
t('grow', function () { return each(function (n) { var a = [1, 2, 3], log = []; var r = a[n](function (v, i) { log.push(i + ':' + v); if (i < 3) a.push(9); return false; }); return [r, log.join(), a.length]; }); });
t('hole', function () { return each(function (n) { var a = [1, 2, 3, 4, 5], log = []; var r = a[n](function (v, i) { log.push(i + ':' + v); if (i === 1) delete a[2]; if (i === 3) delete a[2]; return false; }); return [r, log.join()]; }); });
t('holeproto', function () { return each(function (n) { var a = [1, 2, 3, 4, 5], log = []; Array.prototype[2] = 'P'; try { var r = a[n](function (v, i) { log.push(i + ':' + v); delete a[2]; return false; }); } finally { delete Array.prototype[2]; } return [r, log.join()]; }); });
t('sparse', function () { return each(function (n) { var a = [1, , 3, , 5], log = []; var r = a[n](function (v, i) { log.push(i + ':' + v); return false; }); return [r, log.join()]; }); });
t('dict', function () { return each(function (n) { var a = [1, 2, 3, 4], log = []; var r = a[n](function (v, i) { log.push(i + ':' + v); if (i === 1) { a[100000] = 7; a.length = 4; } return false; }); return [r, log.join()]; }); });
t('getter', function () { return each(function (n) { var a = [1, 2, 3, 4], log = []; var r = a[n](function (v, i) { log.push(i + ':' + v); if (i === 1 || i === 2) Object.defineProperty(a, i === 1 ? 2 : 1, { get: function () { log.push('get'); return 'G'; }, configurable: true }); return false; }); return [r, log.join()]; }); });
t('write', function () { return each(function (n) { var a = [1, 2, 3, 4], log = []; var r = a[n](function (v, i) { log.push(i + ':' + v); a[i + 1] = 'w' + i; a[i] = 'x'; return v === 'w2'; }); return [r, log.join(), a.join()]; }); });
t('frozen', function () { return each(function (n) { var a = Object.freeze([1, 2, 3]); return a[n](function (v) { return v > 1; }); }); });
// 3. callback shapes
t('throw', function () { return each(function (n) { var a = [1, 2, 3, 4], log = []; try { a[n](function (v, i) { log.push(i); if (v === 2 || v === 3) throw new Error('at' + i); return false; }); } catch (e) { log.push(e.message); } return log.join(); }); });
t('this', function () { return each(function (n) { var o = { s: 0 }; [1, 2, 3][n](function (v) { this.s += v; return false; }, o); var strict = []; [1, 2][n](function () { 'use strict'; strict.push(typeof this); return false; }, 5); var sloppy = []; [1, 2][n](function () { sloppy.push(typeof this); return false; }, 5); return [o.s, strict.join(), sloppy.join()]; }); });
t('locals', function () { return each(function (n) { var log = []; [1, 2, 3][n](function (v, i, arr, extra) { var seen = typeof x + typeof extra + typeof y; var x = v; let y = i; log.push(seen); v = null; i = {}; arr = 0; return false; }); return log.join(); }); });
t('closures', function () { return each(function (n) { var fs = []; [1, 2, 3][n](function (v, i) { var local = v * 10; fs.push(function () { return v + ':' + i + ':' + local++; }); return false; }); return fs.map(function (f) { return f() + f(); }).join(); }); });
t('arguments', function () { return each(function (n) { var saved = []; [7, 8][n](function () { saved.push(arguments); arguments[0] = 'm'; return false; }); return saved.map(function (a) { return a.length + a[0] + a[1]; }).join(); }); });
t('nested', function () { return each(function (n) { var a = [[1, 2], [3, 4], [5, 6]], log = []; var r = a[n](function (row, i) { var inner = row[n](function (v) { log.push(v); return v === 4; }); log.push('/'); return inner === 4 || inner === true || inner === 1; }); return [r, log.join('')]; }); });
t('recursive', function () { return each(function (n) { var log = []; function walk(node) { log.push(node.v); return node.kids[n](walk); } var r = walk({ v: 1, kids: [{ v: 2, kids: [{ v: 3, kids: [] }] }, { v: 4, kids: [] }] }); return [typeof r, log.join('')]; }); });
t('reenter', function () { return each(function (n) { var a = [1, 2, 3], log = []; function cb(v, i) { log.push(v); if (v === 2 && log.length < 6) a[n](cb); return false; } a[n](cb); return log.join(''); }); });
t('generator', function () { return each(function (n) { var r = [1, 2, 3][n](function* (v) { yield v; }); return typeof r === 'object' && r ? (Array.isArray(r) ? r.length + typeof r[0] : 'o') : r; }); });
t('async', function () { return each(function (n) { var r = [1, 2, 3][n](async function (v) { return false; }); return typeof r === 'object' && r ? (Array.isArray(r) ? r.length + typeof r[0] : 'o') : r; }); });
t('asyncawait', function () { return each(function (n) { var seen = []; var r = [1, 2, 3][n](async function (v, i) { seen.push(i); await v; seen.push('late'); return false; }); return [typeof r === 'object' && r ? (Array.isArray(r) ? r.length + typeof r[0] : 'o') : r, seen.join('')]; }); });
t('genyield', function () { return each(function (n) { var gens = []; [1, 2, 3][n](function* (v, i) { yield v + i; yield arguments.length; }); var r = [4, 5][n](function* (v, i, a) { gens.push(arguments); yield v; }); return typeof r + gens.length; }); });
t('arrow', function () { return each(function (n) { var k = 2; return [1, 2, 3][n]((v) => v === k); }); });
t('classctor', function () { return each(function (n) { return [1][n](class { }); }); });
t('bound', function () { return each(function (n) { return [1, 2, 3][n](function (v) { return v === this.k; }.bind({ k: 2 })); }); });
t('native', function () { return each(function (n) { return [0, 1, 2][n](Boolean); }); });
t('trycatch', function () { return each(function (n) { var log = []; var r = [1, 2, 3][n](function (v) { try { if (v === 2) throw v; return false; } catch (e) { log.push('c' + e); return false; } finally { log.push('f' + v); } }); return [r, log.join()]; }); });
// 4. map / filter results
t('species', function () { var log = []; class A extends Array { constructor(n) { super(n); log.push('new' + n); } } var a = A.from([1, 2, 3]); log.length = 0; var m = a.map(function (v) { return v * 2; }), f = a.filter(function (v) { return v > 1; }); return [m instanceof A, f instanceof A, m.join(), f.join(), log.join()]; });
t('speciesproxy', function () { var log = []; var a = [1, 2, 3]; a.constructor = { [Symbol.species]: function (n) { return new Proxy([], { defineProperty: function (t, k, d) { log.push('def' + String(k)); return Reflect.defineProperty(t, k, d); } }); } }; var m = a.map(function (v) { log.push('cb' + v); return v; }); return [m.length, log.join()]; });
t('mapholes', function () { var a = [1, , 3, , ,]; var m = a.map(function (v) { return v * 2; }); return [m.length, 1 in m, m.join()]; });
t('mapgrow', function () { var a = [1, 2, 3]; var m = a.map(function (v, i) { a.push(v); return v; }); return [m.length, m.join(), a.length]; });
t('filterkeep', function () { var objs = [{ n: 1 }, { n: 2 }, { n: 3 }]; var f = objs.filter(function (o, i) { objs[i] = null; return o.n !== 2; }); return f.map(function (o) { return o.n; }).join(); });
t('findobj', function () { var objs = [{ n: 1 }, { n: 2 }, { n: 3 }]; var f = objs.find(function (o, i) { objs[i] = null; return o.n === 2; }); var g = objs.findLast(function (o) { return o === null; }); return [f.n, g, objs.findIndex(function (o) { return o && o.n === 3; })]; });
// 5. non-Array receivers and big indices take the ordinary path
t('arraylike', function () { return each(function (n) { var log = []; var r = Array.prototype[n].call({ length: 3, 0: 'a', 2: 'c' }, function (v, i) { log.push(i + ':' + v); return false; }); return [r, log.join()]; }); });
t('string', function () { return each(function (n) { return Array.prototype[n].call('abc', function (v) { return v === 'b'; }); }); });
t('proxy', function () { return each(function (n) { var log = []; var p = new Proxy([1, 2], { get: function (t, k) { log.push(String(k)); return t[k]; }, has: function (t, k) { log.push('has' + String(k)); return k in t; } }); p[n](function () { return false; }); return log.join(); }); });
t('long', function () { var a = []; for (var i = 0; i < 3000; i++) a.push(i); var s = 0; a.forEach(function (v) { s += v; }); return [s, a.find(function (v) { return v === 2999; }), a.findLastIndex(function (v) { return v === 0; }), a.map(function (v) { return v + 1; })[2999], a.filter(function (v) { return v % 3 === 0; }).length, a.some(function (v) { return v < 0; }), a.every(function (v) { return v >= 0; })]; });
out.join('\n');
