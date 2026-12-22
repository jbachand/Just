// BLT-06 capture prelude: logging iterators for the Iterator helper table (loaded by both jsc and Just).
var L = [];
function log(s) { L.push(s); }
var IP = Iterator.prototype;
function fmt(x) {
  if (x === null) return 'null';
  if (typeof x === 'object') {
    if (Array.isArray(x)) { var s = ''; for (var i = 0; i < x.length; i++) s += (i ? ',' : '') + fmt(x[i]); return '[' + s + ']'; }
    var ks = Object.keys(x), t = '';
    for (var j = 0; j < ks.length; j++) t += (j ? ',' : '') + ks[j] + ':' + fmt(x[ks[j]]);
    return '{' + t + '}';
  }
  if (typeof x === 'function') return 'fn';
  if (typeof x === 'symbol') return 'sym';
  if (typeof x === 'string') return '"' + x + '"';
  if (Object.is(x, -0)) return '-0';
  return String(x);
}
function show(v) { return fmt(v); }
// A result object whose reads are logged.
function res(v, d) {
  return { get done() { log('done'); return d; }, get value() { log('value'); return v; } };
}
// A logging iterator over 0..n-1. o: throwAt (next throws at that index), noReturn, retThrow, retPrim, retNC.
function it(n, o) {
  o = o || {};
  var i = 0;
  return {
    get next() {
      log('get next');
      return function () {
        log('next');
        if (o.throwAt === i) throw new Error('next' + i);
        if (i < n) { var v = i; i++; return res(v, false); }
        return res(undefined, true);
      };
    },
    get return() {
      log('get return');
      if (o.noReturn) return undefined;
      if (o.retNC) return 1;
      return function () {
        log('return(' + arguments.length + ')');
        if (o.retThrow) throw new Error('ret');
        return o.retPrim ? 1 : {};
      };
    }
  };
}
// An iterable whose @@iterator opens it(n, o).
function able(n, o) {
  var r = {};
  r[Symbol.iterator] = function () { log('open'); return it(n, o); };
  return r;
}
function cb(name, f) {
  return function (a, b, c) {
    log(name + '(' + fmt(a) + ',' + fmt(b) + (arguments.length > 2 ? ',' + fmt(c) : '') + ')');
    return f ? f(a, b, c) : a;
  };
}
function boom() { throw new Error('cb'); }
function nx(h) { var r = h.next(); return (r.done ? 'D' : '') + fmt(r.value); }
function drain(h) {
  var s = '';
  for (var k = 0; k < 30; k++) { var r = h.next(); if (r.done) return s + '|D'; s += (k ? ';' : '') + fmt(r.value); }
  return s;
}
function fin(v) { return L.join(',') + '|' + show(v); }
function thr(e) { return L.join(',') + '|THROW ' + ((e instanceof Error) ? e.name + ': ' + e.message : fmt(e)); }
