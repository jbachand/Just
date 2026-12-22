// corpus.prelude.js — BLT-20b: helpers for the String-regex / RegExp Symbol differential corpus.
// Evaluated once per case in a FRESH realm (jsc: $262.createRealm(); Just: JustContext.newRealm()), then the case
// line `C(kind, pattern, flags, lastIndex, op, subject, arg)` runs and its value is the recorded result:
//   <show(result) | E<Name>:<message>> [li=<lastIndex after>] [log=<observable calls, in order>]
// Copied verbatim to Tests/JustTests/Golden/stringregex.corpus.prelude.js by capture.sh.
var log = [];
function L(s) { log.push(s); }
function hx(c) { return ("000" + c.toString(16)).slice(-4); }
function q(s) {
  var o = '"';
  for (var i = 0; i < s.length; i++) {
    var c = s.charCodeAt(i);
    o += (c < 0x20 || c > 0x7e || c === 34 || c === 92) ? "\\u" + hx(c) : s.charAt(i);
  }
  return o + '"';
}
function show(v, d) {
  d = d || 0;
  if (d > 5) return "...";
  if (v === undefined) return "u";
  if (v === null) return "N";
  var t = typeof v;
  if (t === "number") return (v === 0 && 1 / v < 0) ? "-0" : String(v);
  if (t === "string") return q(v);
  if (t === "boolean") return v ? "T" : "F";
  if (t === "symbol" || t === "function") return t;
  var ks = Object.getOwnPropertyNames(v), o, i, k, extra = "";
  if (Array.isArray(v)) {
    o = "[";
    for (i = 0; i < v.length; i++) o += (i ? "," : "") + show(v[i], d + 1);
    o += "]";
    for (i = 0; i < ks.length; i++) {
      k = ks[i];
      if (k === "length" || String(k >>> 0) === k) continue;
      extra += " " + k + "=" + show(v[k], d + 1);
    }
    return extra ? o + "{" + extra.slice(1) + "}" : o;
  }
  o = Object.getPrototypeOf(v) === null ? "{0|" : "{";
  for (i = 0; i < ks.length; i++) o += (i ? "," : "") + ks[i] + ":" + show(v[ks[i]], d + 1);
  return o + "}";
}
function subject(s) {
  if (s === "#null") return null;
  if (s === "#undef") return undefined;
  if (s === "#num") return 12.5;
  if (s === "#obj") return { toString: function () { L("this.toString"); return "abab"; } };
  return s;
}
function fakeResult(n) {
  var o = { length: 3, 0: "a" + n, 1: n === 1 ? undefined : 7, 2: { toString: function () { L("cap.toString"); return "c"; } } };
  Object.defineProperty(o, "index", { get: function () { L("index"); return n - 1; } });
  Object.defineProperty(o, "groups", { get: function () { L("groups"); return n === 2 ? { g: "G" } : undefined; } });
  return o;
}
var FLAGNAMES = ["hasIndices", "global", "ignoreCase", "multiline", "dotAll", "unicode", "unicodeSets", "sticky"];
function toggle(F, c) { return F.indexOf(c) >= 0 ? F.replace(c, "") : F + c; }
// claims "g" off for a global regexp; for a non-global one claims "d" only (claiming "g" there loops forever, by spec)
function dropG(F) { return F.indexOf("g") >= 0 ? F.replace("g", "") : F + "d"; }
function mk(kind, P, F, LI) {
  var re0, re, ox, cnt = 0;
  if (kind === "str") return { re: P, li: null };
  if (kind === "fake") {
    re = {};
    re[Symbol.match] = function (s) { L("fake.match:" + s); return "M"; };
    re[Symbol.matchAll] = function (s) { L("fake.matchAll:" + s); return [].values(); };
    re[Symbol.replace] = function (s, r) { L("fake.replace:" + s + ":" + typeof r); return "R"; };
    re[Symbol.search] = function (s) { L("fake.search:" + s); return 42; };
    re[Symbol.split] = function (s, l) { L("fake.split:" + s + ":" + l); return ["S"]; };
    return { re: re, li: null };
  }
  if (kind === "isre") {
    re = { toString: function () { L("isre.toString"); return P; } };
    re[Symbol.match] = true;
    Object.defineProperty(re, "flags", { get: function () { L("isre.flags"); return F; } });
    return { re: re, li: null };
  }
  if (kind === "protox") {
    ox = RegExp.prototype.exec;
    RegExp.prototype.exec = function (s) { L("pexec@" + this.lastIndex); return ox.call(this, s); };
  } else if (kind === "protoflags") {
    FLAGNAMES.concat(["flags"]).forEach(function (k) {
      var g = Object.getOwnPropertyDescriptor(RegExp.prototype, k).get;
      Object.defineProperty(RegExp.prototype, k, { get: function () { L("p." + k); return g.call(this); }, configurable: true });
    });
  } else if (kind === "protosym") {
    var sm = RegExp.prototype[Symbol.split];
    RegExp.prototype[Symbol.split] = function (s, l) { L("p.split"); return sm.call(this, s, l); };
  }
  if (kind === "sub") {
    class R extends RegExp {}
    re0 = new R(P, F);
  } else if (kind === "subx") {
    class R extends RegExp { exec(s) { L("exec@" + this.lastIndex); return super.exec(s); } }
    re0 = new R(P, F);
  } else {
    re0 = new RegExp(P, F);
  }
  re = re0;
  switch (kind) {
  case "ownx":
    re0.exec = function (s) { L("exec@" + this.lastIndex); return RegExp.prototype.exec.call(this, s); };
    break;
  case "flags":
    Object.defineProperty(re0, "flags", { get: function () { L("flags"); return F; } });
    break;
  case "flagsg":
    Object.defineProperty(re0, "flags", { get: function () { L("flags"); return dropG(F); } });
    break;
  case "flagsu":
    Object.defineProperty(re0, "flags", { get: function () { L("flags"); return toggle(F, "u"); } });
    break;
  case "getters":
    FLAGNAMES.forEach(function (k) {
      var g = Object.getOwnPropertyDescriptor(RegExp.prototype, k).get;
      Object.defineProperty(re0, k, { get: function () { L(k); return g.call(this); } });
    });
    break;
  case "liobj":
    re0.lastIndex = { valueOf: function () { L("li.valueOf"); return LI === undefined ? 0 : LI; } };
    LI = undefined;
    break;
  case "species":
    re0.constructor = {};
    re0.constructor[Symbol.species] = function (src, fl) { L("species:" + src + "/" + fl); return new RegExp(src, fl); };
    break;
  case "speciesbad":
    re0.constructor = {};
    re0.constructor[Symbol.species] = function () { L("speciesbad"); return {}; };
    break;
  case "fakeexec":
    re0.exec = function () { cnt++; L("fx" + cnt + "@" + this.lastIndex); return cnt > 2 ? null : fakeResult(cnt); };
    break;
  case "execnull":
    re0.exec = function () { L("xnull@" + this.lastIndex); return null; };
    break;
  case "execprim":
    re0.exec = function () { L("xprim"); return 1; };
    break;
  case "execnoncall":
    re0.exec = 5;
    break;
  case "execthrow":
    re0.exec = function () { L("xthrow"); throw new RangeError("boom"); };
    break;
  case "execlast":
    re0.exec = function (s) { var m = RegExp.prototype.exec.call(this, s); L("xl@" + this.lastIndex); if (m) this.lastIndex = 100; return m; };
    break;
  case "proxy":
    re = new Proxy(re0, {
      get: function (t, k) {
        L("get:" + String(k));
        if (k === "exec") return function (s) { L("exec@" + t.lastIndex); return t.exec(s); };
        return Reflect.get(t, k, t);
      },
      set: function (t, k, v) { L("set:" + String(k) + "=" + show(v)); return Reflect.set(t, k, v, t); },
      has: function (t, k) { L("has:" + String(k)); return Reflect.has(t, k); }
    });
    break;
  }
  if (LI !== undefined) re0.lastIndex = LI;
  if (kind === "lifrozen") Object.defineProperty(re0, "lastIndex", { writable: false });
  return { re: re, li: re0 };
}
function rv(x) {
  if (x === "#fn") return function () {
    var a = [];
    for (var i = 0; i < arguments.length; i++) a.push(arguments[i]);
    L("fn" + show(a));
    return "<" + a[0] + ">";
  };
  if (x === "#fnobj") return function (m) { return { toString: function () { L("ts:" + m); return "[" + m + "]"; } }; };
  if (x === "#fnthrow") return function () { L("fnthrow"); throw new TypeError("fnboom"); };
  if (x === "#obj") return { toString: function () { L("rv.toString"); return "$&!"; } };
  if (x === "#undef") return undefined;
  return x;
}
function lim(x) {
  if (x === "#obj") return { valueOf: function () { L("lim"); return 2; } };
  return x;
}
function all(it) {
  var a = [];
  for (var i = 0; i < 30; i++) { var n = it.next(); if (n.done) break; a.push(n.value); }
  return a;
}
function OP(op, re, s, x) {
  var S = String.prototype;
  switch (op) {
  case "match": return S.match.call(s, re);
  case "matchAll": return all(S.matchAll.call(s, re));
  case "search": return S.search.call(s, re);
  case "replace": return S.replace.call(s, re, rv(x));
  case "replaceAll": return S.replaceAll.call(s, re, rv(x));
  case "split": return S.split.call(s, re, lim(x));
  case "exec": return re.exec(s);
  case "test": return re.test(s);
  case "@match": return RegExp.prototype[Symbol.match].call(re, s);
  case "@matchAll": return all(RegExp.prototype[Symbol.matchAll].call(re, s));
  case "@search": return RegExp.prototype[Symbol.search].call(re, s);
  case "@replace": return RegExp.prototype[Symbol.replace].call(re, s, rv(x));
  case "@split": return RegExp.prototype[Symbol.split].call(re, s, lim(x));
  }
  throw new Error("bad op " + op);
}
function C(kind, P, F, LI, op, s, x) {
  var r, m;
  try {
    m = mk(kind, P, F, LI);
    r = show(OP(op, m.re, subject(s), x));
  } catch (e) {
    r = "E" + e.name + ":" + e.message;
  }
  if (m && m.li) r += " li=" + show(Object.getOwnPropertyDescriptor(m.li, "lastIndex").value);
  return r + (log.length ? " log=" + q(log.join(",")).slice(1, -1) : "");
}
