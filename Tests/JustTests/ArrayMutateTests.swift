// ArrayMutateTests.swift — BLT-10 (Builtins/ArrayMutate*.swift): the Array constructor, from/of/isArray, the
// mutators, sort and the ES2023 copies. Every expected value was captured from the system jsc:
//   * jsCases: JS through JustContext.eval, rendered by `show` (the JS twin below ran under jsc to produce the
//     right column: `[e0,e1,_]/len` for array-likes, `_` = hole (no property), "Name: message" for errors,
//     "throw:x" for a non-Error throw). The sources use no string or array literals and no element access
//     (PARSE-16 in flight): a case the compiler refuses is counted as skipped, and runs once the construct compiles.
//       function fmt(x){ return (x !== null && typeof x === 'object') ? 'obj' : (typeof x === 'function' ? 'fn' : String(x)); }
//       function show(v){ if (v !== null && typeof v === 'object') { var n=v.length; if (typeof n!=='number') return 'obj';
//         var s=[]; for (var i=0;i<n && i<60;i++) s.push((i in v)? fmt(v[i]) : '_'); return '['+s.join(',')+']/'+n; } return fmt(v); }
//   * the natives through the runtime API: |this| null/undefined texts, the sort comparator call sequence, leaks.
// The sort call-sequence cases (hash of every comparator call) pin JSC's powersort/insertion order exactly.

import XCTest
@testable import Just

final class ArrayMutateTests: XCTestCase {

    static let jsCases: [(String, String)] = [
        ("Array(3)",
         "[_,_,_]/3"),
        ("new Array(2, 3)",
         "[2,3]/2"),
        ("Array()",
         "[]/0"),
        ("Array(0)",
         "[]/0"),
        ("new Array(-1)",
         "RangeError: Array length must be a positive integer of safe magnitude."),
        ("Array(1.5)",
         "RangeError: Array length must be a positive integer of safe magnitude."),
        ("Array(NaN)",
         "RangeError: Array length must be a positive integer of safe magnitude."),
        ("Array(4294967296)",
         "RangeError: Array length must be a positive integer of safe magnitude."),
        ("Array(4294967295).length",
         "4294967295"),
        ("Array(true)",
         "[true]/1"),
        ("Array(undefined)",
         "[undefined]/1"),
        ("Array(-0)",
         "[]/0"),
        ("Array.length",
         "1"),
        ("Array.of.length",
         "0"),
        ("Array.from.length",
         "1"),
        ("Array.isArray.length",
         "1"),
        ("Array.prototype.length",
         "0"),
        ("Array.isArray(Array.prototype)",
         "true"),
        ("Array.isArray(Array(2))",
         "true"),
        ("Array.isArray({length: 0})",
         "false"),
        ("Array.isArray()",
         "false"),
        ("Array.prototype.constructor === Array",
         "true"),
        ("Array.of(1, 2, 3)",
         "[1,2,3]/3"),
        ("Array.of()",
         "[]/0"),
        ("Array.of(undefined)",
         "[undefined]/1"),
        ("function C(n) { this.n = n } C.of = Array.of; C.of(1, 2)",
         "[1,2]/2"),
        ("function C(n) { this.n = n } C.of = Array.of; C.of(1, 2).n",
         "2"),
        ("function C(n) { this.n = n } C.of = Array.of; Array.isArray(C.of(1, 2))",
         "false"),
        ("var o = {of: Array.of}; o.of(4, 5)",
         "[4,5]/2"),
        ("function F() { return Object.freeze({}) } F.of = Array.of; F.of(1)",
         "TypeError: Attempting to define property on object that is not extensible."),
        ("Array.from({length: 3, 0: 1, 2: 3})",
         "[1,undefined,3]/3"),
        ("Array.from({length: 2, 0: 1, 1: 2}, function (x, k) { return x * 10 + k })",
         "[10,21]/2"),
        ("Array.from({length: 2, 0: 1, 1: 2}, function (x) { return this.m * x }, {m: 3})",
         "[3,6]/2"),
        ("Array.from(Array.of(1, 2, 3))",
         "[1,2,3]/3"),
        ("var s = new Set(); s.add(1); s.add(2); s.add(1); Array.from(s)",
         "[1,2]/2"),
        ("var m = new Map(); m.set(1, 2); Array.from(m).length",
         "1"),
        ("var s = new Set(); s.add(4); Array.from(s, function (x, k) { return x + k })",
         "[4]/1"),
        ("Array.from(null)",
         "TypeError: Array.from requires an array-like object - not null or undefined"),
        ("Array.from(undefined)",
         "TypeError: Array.from requires an array-like object - not null or undefined"),
        ("Array.from(Array.of(1), 5)",
         "TypeError: Array.from requires that the second argument, when provided, be a function"),
        ("Array.from({length: -1})",
         "[]/0"),
        ("Array.from({length: 4294967296})",
         "RangeError: Array length must be a positive integer of safe magnitude."),
        ("Array.from(5)",
         "[]/0"),
        ("function C(n) { this.n = n } C.from = Array.from; C.from({length: 2, 0: 5, 1: 6})",
         "[5,6]/2"),
        ("function C(n) { this.n = n } C.from = Array.from; C.from({length: 2, 0: 5, 1: 6}).n",
         "2"),
        ("function C() {} C.from = Array.from; var s = new Set(); s.add(7); C.from(s)",
         "[7]/1"),
        ("function F() { return Object.freeze({}) } F.from = Array.from; F.from({length: 1, 0: 1})",
         "TypeError: Attempting to define property on object that is not extensible."),
        ("Array.from({length: 2, 0: 1, 1: 2}, function () { throw 7 })",
         "throw:7"),
        ("var a = Array.of(1, 2); a.push(3, 4)",
         "4"),
        ("var a = Array.of(1, 2); a.push(3, 4); a",
         "[1,2,3,4]/4"),
        ("var a = Array(3); a.push(1); a",
         "[_,_,_,1]/4"),
        ("var a = Array.of(); a.push(); a",
         "[]/0"),
        ("var o = {length: 2, 0: 1, 1: 2, push: Array.prototype.push}; o.push(9); o",
         "[1,2,9]/3"),
        ("var o = {length: 9007199254740991, push: Array.prototype.push}; o.push(1)",
         "TypeError: push cannot produce an array of length larger than (2 ** 53) - 1"),
        ("var o = {length: 9007199254740991, push: Array.prototype.push}; o.push()",
         "9007199254740991"),
        ("var o = {length: 4294967295, push: Array.prototype.push}; o.push(7); o.length",
         "4294967296"),
        ("var o = {length: 4294967295, push: Array.prototype.push}; o.push(7); o.at = Array.prototype.at; o.at(-1)",
         "7"),
        ("var o = {length: -5, push: Array.prototype.push}; o.push(1); o",
         "[1]/1"),
        ("var o = {push: Array.prototype.push}; o.push(); o.length",
         "0"),
        ("var a = Object.freeze(Array.of(1, 2)); a.push(3)",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Object.freeze(Array.of()); a.push()",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Object.preventExtensions(Array.of(1)); a.push(2)",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Object.seal(Array.of(1)); a.push(2)",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Array.of(1, 2); Object.defineProperty(a, 'length', {writable: false}); a.push(3)",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Array.of(1, 2, 3); a.pop()",
         "3"),
        ("var a = Array.of(1, 2, 3); a.pop(); a",
         "[1,2]/2"),
        ("var a = Array(3); a.pop()",
         "undefined"),
        ("var a = Array(3); a.pop(); a",
         "[_,_]/2"),
        ("var a = Array.of(); a.pop(); a",
         "[]/0"),
        ("var o = {length: 3, 1: 5, pop: Array.prototype.pop}; o.pop()",
         "undefined"),
        ("var o = {length: 3, 1: 5, 2: 6, pop: Array.prototype.pop}; o.pop(); o",
         "[_,5]/2"),
        ("var o = {pop: Array.prototype.pop}; o.pop(); o.length",
         "0"),
        ("var o = {length: 9007199254740992, 9007199254740990: 4, pop: Array.prototype.pop}; o.pop() + o.length",
         "9007199254740994"),
        ("var a = Object.freeze(Array.of(1, 2)); a.pop()",
         "TypeError: Unable to delete property."),
        ("var a = Object.freeze(Array.of()); a.pop()",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Object.seal(Array.of(1)); a.pop()",
         "TypeError: Unable to delete property."),
        ("var a = Array.of(1, 2, 3); a.shift()",
         "1"),
        ("var a = Array.of(1, 2, 3); a.shift(); a",
         "[2,3]/2"),
        ("var a = Array.of(1, 2, 3); a.length = 5; a.shift(); a",
         "[2,3,_,_]/4"),
        ("var a = Array(2); a.shift(); a",
         "[_]/1"),
        ("var o = {length: 3, 0: 1, 2: 3, shift: Array.prototype.shift}; o.shift()",
         "1"),
        ("var o = {length: 3, 0: 1, 2: 3, shift: Array.prototype.shift}; o.shift(); o",
         "[_,3]/2"),
        ("var a = Object.freeze(Array.of(1, 2)); a.shift()",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Object.freeze(Array.of()); a.shift()",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Array.of(1, 2); a.unshift(7, 8)",
         "4"),
        ("var a = Array.of(1, 2); a.unshift(7, 8); a",
         "[7,8,1,2]/4"),
        ("var a = Array(2); a.unshift(1); a",
         "[1,_,_]/3"),
        ("var a = Array.of(1, 2); a.length = 3; a.unshift(0); a",
         "[0,1,2,_]/4"),
        ("var o = {length: 2, 0: 1, 1: 2, unshift: Array.prototype.unshift}; o.unshift(7, 8); o",
         "[7,8,1,2]/4"),
        ("var o = {length: 3, 1: 2, unshift: Array.prototype.unshift}; o.unshift(9); o",
         "[9,_,2,_]/4"),
        ("var o = {length: 9007199254740991, unshift: Array.prototype.unshift}; o.unshift(1)",
         "TypeError: unshift cannot produce an array of length larger than (2 ** 53) - 1"),
        ("var o = {length: 9007199254740991, unshift: Array.prototype.unshift}; o.unshift()",
         "9007199254740991"),
        ("var a = Object.freeze(Array.of(1, 2)); a.unshift(0)",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Object.freeze(Array.of()); a.unshift()",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Array.of(1, 2, 3, 4, 5); a.splice(1, 2)",
         "[2,3]/2"),
        ("var a = Array.of(1, 2, 3, 4, 5); a.splice(1, 2); a",
         "[1,4,5]/3"),
        ("var a = Array.of(1, 2, 3, 4, 5); a.splice(1); a",
         "[1]/1"),
        ("var a = Array.of(1, 2, 3, 4, 5); a.splice(); a",
         "[1,2,3,4,5]/5"),
        ("var a = Array.of(1, 2, 3, 4, 5); a.splice(-2, 1, 9, 9, 9); a",
         "[1,2,3,9,9,9,5]/7"),
        ("var a = Array.of(1, 2, 3, 4, 5); a.splice(1, 0, 7); a",
         "[1,7,2,3,4,5]/6"),
        ("var a = Array.of(1, 2, 3, 4, 5); a.splice(10, 1)",
         "[]/0"),
        ("var a = Array.of(1, 2, 3, 4, 5); a.splice(1, -3); a",
         "[1,2,3,4,5]/5"),
        ("var a = Array.of(1, 2, 3, 4, 5); a.splice(1.7, 1.2)",
         "[2]/1"),
        ("var a = Array.of(1, 2, 3, 4, 5); a.splice(-Infinity, Infinity)",
         "[1,2,3,4,5]/5"),
        ("var a = Array.of(1, 2, 3); a.length = 6; a.splice(1, 1)",
         "[2]/1"),
        ("var a = Array.of(1, 2, 3); a.length = 6; a.splice(1, 1); a",
         "[1,3,_,_,_]/5"),
        ("var a = Array.of(1, 2, 3); a.length = 6; a.splice(1, 4)",
         "[2,3,_,_]/4"),
        ("var a = Array.of(1, 2, 3); a.length = 6; a.splice(0, 1, 7, 8); a",
         "[7,8,2,3,_,_,_]/7"),
        ("var o = {length: 4, 0: 1, 2: 3, splice: Array.prototype.splice}; o.splice(0, 2, 5)",
         "[1,_]/2"),
        ("var o = {length: 4, 0: 1, 2: 3, splice: Array.prototype.splice}; o.splice(0, 2, 5); o",
         "[5,3,_]/3"),
        ("var o = {length: 9007199254740991, splice: Array.prototype.splice}; o.splice(0, 0, 1)",
         "TypeError: Splice cannot produce an array of length larger than (2 ** 53) - 1"),
        ("var o = {length: 9007199254740991, 9007199254740989: 3, splice: Array.prototype.splice}; o.splice(9007199254740988, 1)",
         "[_]/1"),
        ("var o = {length: 9007199254740991, 9007199254740989: 3, splice: Array.prototype.splice}; o.splice(9007199254740988, 1); o.length",
         "9007199254740990"),
        ("var a = Object.freeze(Array.of(1, 2)); a.splice(0, 1)",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Object.freeze(Array.of(1)); a.splice(0, 0)",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Object.freeze(Array.of()); a.splice()",
         "TypeError: Attempted to assign to readonly property."),
        ("function S(n) { this.len = n } var a = Array.of(1, 2, 3); a.constructor = S; a.splice(0, 1)",
         "[1]/1"),
        ("function S(n) { this.len = n } Object.defineProperty(S, Symbol.species, {value: S}); var a = Array.of(1, 2, 3); a.constructor = S; a.splice(0, 2)",
         "[1,2]/2"),
        ("function S(n) { this.len = n } Object.defineProperty(S, Symbol.species, {value: S}); var a = Array.of(1, 2, 3); a.constructor = S; a.splice(0, 2).len",
         "2"),
        ("function S(n) { this.len = n } Object.defineProperty(S, Symbol.species, {value: S}); var a = Array.of(1, 2, 3); a.constructor = S; a.splice(0, 2) instanceof S",
         "true"),
        ("function S(n) {} Object.defineProperty(S, Symbol.species, {value: null}); var a = Array.of(1, 2, 3); a.constructor = S; Array.isArray(a.splice(0, 1))",
         "true"),
        ("function S(n) {} Object.defineProperty(S, Symbol.species, {value: function () { return 1 }}); var a = Array.of(1, 2, 3); a.constructor = S; a.splice(0, 1)",
         "[1]/1"),
        ("function S(n) {} Object.defineProperty(S, Symbol.species, {value: Math.max}); var a = Array.of(1, 2, 3); a.constructor = S; a.splice(0, 1)",
         "TypeError: Species construction did not get a valid constructor"),
        ("var a = Array.of(1, 2, 3); a.constructor = 5; a.splice(0, 1)",
         "TypeError: Species construction did not get a valid constructor"),
        ("var a = Array.of(1, 2, 3); a.constructor = {}; a.splice(0, 1)",
         "[1]/1"),
        ("var a = Array.of(1, 2, 3); a.constructor = undefined; a.splice(0, 1)",
         "[1]/1"),
        ("var a = Array.of(1, 2, 3); a.constructor = null; a.splice(0, 1)",
         "TypeError: Species construction did not get a valid constructor"),
        ("function S(n) {} Object.defineProperty(S, Symbol.species, {value: 7}); var a = Array.of(1, 2, 3); a.constructor = S; a.splice(0, 1)",
         "TypeError: Species construction did not get a valid constructor"),
        ("function S(n) {} Object.defineProperty(S, Symbol.species, {value: (x) => x}); var a = Array.of(1, 2, 3); a.constructor = S; a.splice(0, 1)",
         "TypeError: Species construction did not get a valid constructor"),
        ("function F() { return Object.freeze({}) } Object.defineProperty(F, Symbol.species, {value: F}); var a = Array.of(1, 2, 3); a.constructor = F; a.splice(0, 1)",
         "TypeError: Attempting to define property on object that is not extensible."),
        ("function S(n) { this.len = n } Object.defineProperty(S, Symbol.species, {value: S}); var o = {length: 2, 0: 1, 1: 2, constructor: S, splice: Array.prototype.splice}; Array.isArray(o.splice(0, 1))",
         "true"),
        ("var n = 0; function S(k) { n = k } Object.defineProperty(S, Symbol.species, {get: function () { return S }}); var a = Array.of(1, 2, 3); a.constructor = S; a.splice(1, 5); n",
         "2"),
        ("var a = Array.of(5, 1, 10, 2); a.sort()",
         "[1,10,2,5]/4"),
        ("var a = Array.of(5, 1, 10, 2); a.sort(function (x, y) { return x - y })",
         "[1,2,5,10]/4"),
        ("var a = Array.of(5, 1, 10, 2); a.sort(undefined)",
         "[1,10,2,5]/4"),
        ("var a = Array.of(1, 2, 3); a.sort(function () { return false })",
         "[3,2,1]/3"),
        ("var a = Array.of(1, 2, 3); a.sort(function () { return true })",
         "[1,2,3]/3"),
        ("var a = Array.of(1, 2, 3, 4, 5, 6, 7, 8, 9); a.sort(function () { return false })",
         "[9,8,7,6,5,4,3,2,1]/9"),
        ("var a = Array.of(13, 2, 23, 1, 12, 3, 33, 22, 11, 21, 31, 32); a.sort(function (x, y) { return x % 10 - y % 10 })",
         "[1,11,21,31,2,12,22,32,13,23,3,33]/12"),
        ("var a = Array.of(13, 2, 23, 1, 12, 3, 33, 22, 11, 21, 31, 32); a.sort(function (x, y) { return (x % 10 > y % 10) })",
         "[31,21,11,1,32,22,12,2,33,3,23,13]/12"),
        ("var a = Array.of(3, 1, 2); a.sort(function (x, y) { return {valueOf: function () { return x - y }} })",
         "[1,2,3]/3"),
        ("var a = Array.of(3, 1, 2); a.sort(function () { return NaN })",
         "[3,1,2]/3"),
        ("var a = Array.of(3, 1, 2); a.sort(function (x, y) { return y - x })",
         "[3,2,1]/3"),
        ("var a = Array.of(3, undefined, 1); a.length = 5; a.sort(); a",
         "[1,3,undefined,_,_]/5"),
        ("var a = Array.of(3, undefined, 1); a.length = 5; a.sort(function (x, y) { return y - x }); a",
         "[3,1,undefined,_,_]/5"),
        ("var o = {length: 4, 0: 3, 2: 1, 3: undefined, sort: Array.prototype.sort}; o.sort(); o",
         "[1,3,undefined,_]/4"),
        ("var a = Array.of(3, 2, 1); try { a.sort(function () { throw 1 }) } catch (e) {} a",
         "[3,2,1]/3"),
        ("var a = Array.of(3, 2, 1); a.sort(function () { throw 9 })",
         "throw:9"),
        ("var a = Array.of(3, 2, 1); a.sort(function () { return {valueOf: function () { throw 4 }} })",
         "throw:4"),
        ("var a = Array.of(3, 2, 1); a.sort(function () { return Symbol() })",
         "TypeError: Cannot convert a symbol to a number"),
        ("var a = Array.of(3, 2, 1); a.sort(1)",
         "TypeError: Array.prototype.sort requires the comparator argument to be a function or undefined"),
        ("var a = Array.of(3, 2, 1); a.sort(null)",
         "TypeError: Array.prototype.sort requires the comparator argument to be a function or undefined"),
        ("var a = Object.freeze(Array.of(2, 1)); a.sort()",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Object.freeze(Array.of(1)); a.sort()",
         "[1]/1"),
        ("var a = Object.freeze(Array.of()); a.sort()",
         "[]/0"),
        ("var a = Object.seal(Array.of(2, 1)); a.sort(); a",
         "[1,2]/2"),
        ("var a = Array.of(2, 1); a.sort(function (x, y) { a.length = 0; return x - y }); a",
         "[1,2]/2"),
        ("var a = Array.of(2, 1, 3); a.sort(function (x, y) { a.push(9); return x - y }); a",
         "[1,2,3,9,9]/5"),
        ("var a = Array.of(10, 9, 1, -1, -10, 0, 1.5, NaN, Infinity, -Infinity); a.sort()",
         "[-1,-10,-Infinity,0,1,1.5,10,9,Infinity,NaN]/10"),
        ("var a = Array.of(10, 9, 1, -1, -10, 0, 1.5, NaN, Infinity, -Infinity); a.sort(function (x, y) { return x - y })",
         "[-Infinity,-10,-1,0,1,1.5,9,10,NaN,Infinity]/10"),
        ("var h = 0, a = Array(); for (var i = 0; i < 300; i++) a.push((i * 7919) % 101); a.sort(function (x, y) { h = (h * 31 + x * 7 + y) | 0; return x - y }); h",
         "1165493133"),
        ("var h = 0, a = Array(); for (var i = 0; i < 300; i++) a.push((i * 7919) % 101); a.sort(function (x, y) { h = (h * 31 + x * 7 + y) | 0; return x - y }); var g = 0; for (var i = 0; i < 300; i++) g = (g * 17 + a.at(i)) | 0; g",
         "1104858928"),
        ("var h = 0, a = Array(); for (var i = 0; i < 1000; i++) a.push(i % 50 < 30 ? i : 1000 - i); a.sort(function (x, y) { h = (h * 31 + x * 7 + y) | 0; return x - y }); h",
         "-1977700970"),
        ("var h = 0, a = Array(); for (var i = 0; i < 700; i++) a.push((i * 31) % 7); a.sort(function (x, y) { h = (h * 31 + x * 7 + y) | 0; return x > y }); h",
         "-1729721216"),
        ("var h = 0, a = Array(); for (var i = 0; i < 700; i++) a.push(700 - i); a.sort(function (x, y) { h = (h * 31 + x * 7 + y) | 0; return x - y }); h",
         "-378409834"),
        ("var h = 0, a = Array(); for (var i = 0; i < 100; i++) a.push(i); a.sort(function (x, y) { h = (h * 31 + x * 7 + y) | 0; return x - y }); h",
         "1799857071"),
        ("var h = 0, a = Array(); for (var i = 0; i < 7; i++) a.push(7 - i); a.sort(function (x, y) { h = (h * 31 + x * 7 + y) | 0; return x - y }); h",
         "1480665092"),
        ("var a = Array(); for (var i = 0; i < 30; i++) a.push({k: i % 3, i: i}); a.sort(function (x, y) { return x.k - y.k }); var g = 0; for (var i = 0; i < 30; i++) g = g * 3 + a.at(i).i % 7 | 0; g",
         "1774398277"),
        ("var a = Array.of(3, 1, 2); a.toSorted()",
         "[1,2,3]/3"),
        ("var a = Array.of(3, 1, 2); a.toSorted(); a",
         "[3,1,2]/3"),
        ("var a = Array.of(3, undefined, 1); a.length = 5; a.toSorted()",
         "[1,3,undefined,undefined,undefined]/5"),
        ("var a = Array.of(1, 2, 3); a.toSorted(function () { return false })",
         "[3,2,1]/3"),
        ("var o = {length: 3, 0: 2, 2: 1, toSorted: Array.prototype.toSorted}; o.toSorted()",
         "[1,2,undefined]/3"),
        ("var o = {length: 4294967296, toSorted: Array.prototype.toSorted}; o.toSorted()",
         "RangeError: Array length must be a positive integer of safe magnitude."),
        ("var a = Array.of(); a.toSorted(1)",
         "TypeError: Array.prototype.toSorted requires the comparator argument to be a function or undefined"),
        ("var a = Object.freeze(Array.of(2, 1)); a.toSorted()",
         "[1,2]/2"),
        ("var a = Array.of(1, 2, 3); a.length = 4; a.reverse()",
         "[_,3,2,1]/4"),
        ("var a = Array.of(1, 2, 3, 4); a.reverse()",
         "[4,3,2,1]/4"),
        ("var a = Array.of(); a.reverse()",
         "[]/0"),
        ("var o = {length: 4, 0: 1, 1: 2, reverse: Array.prototype.reverse}; o.reverse()",
         "[_,_,2,1]/4"),
        ("var o = {length: 3, 0: 1, 2: 3, reverse: Array.prototype.reverse}; o.reverse()",
         "[3,_,1]/3"),
        ("var a = Object.freeze(Array.of(1, 2)); a.reverse()",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Object.freeze(Array.of(1)); a.reverse()",
         "[1]/1"),
        ("var a = Array(3); a.fill(7)",
         "[7,7,7]/3"),
        ("var a = Array.of(1, 2, 3, 4); a.fill(0, -2)",
         "[1,2,0,0]/4"),
        ("var a = Array.of(1, 2, 3, 4); a.fill(0, 1, 2)",
         "[1,0,3,4]/4"),
        ("var a = Array.of(1, 2, 3, 4); a.fill(0, 3, 1)",
         "[1,2,3,4]/4"),
        ("var a = Array.of(1, 2, 3, 4); a.fill(0, NaN, Infinity)",
         "[0,0,0,0]/4"),
        ("var a = Array.of(1, 2, 3, 4); a.fill()",
         "[undefined,undefined,undefined,undefined]/4"),
        ("var o = {length: 2, fill: Array.prototype.fill}; o.fill(5)",
         "[5,5]/2"),
        ("var a = Object.freeze(Array.of(1)); a.fill(0)",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Object.freeze(Array.of()); a.fill(0)",
         "[]/0"),
        ("var a = Array.of(1, 2, 3, 4, 5); a.copyWithin(0, 3)",
         "[4,5,3,4,5]/5"),
        ("var a = Array.of(1, 2, 3, 4, 5); a.copyWithin(1, 0)",
         "[1,1,2,3,4]/5"),
        ("var a = Array.of(1, 2, 3, 4, 5); a.copyWithin(-2, 0, 1)",
         "[1,2,3,1,5]/5"),
        ("var a = Array.of(1, 2, 3, 4, 5); a.copyWithin(0, 1, -1)",
         "[2,3,4,4,5]/5"),
        ("var a = Array.of(1, 2, 3); a.length = 5; a.copyWithin(0, 2)",
         "[3,_,_,_,_]/5"),
        ("var o = {length: 5, 0: 1, 3: 4, copyWithin: Array.prototype.copyWithin}; o.copyWithin(1, 0, 4)",
         "[1,1,_,_,4]/5"),
        ("var o = {length: 9007199254740991, 9007199254740990: 8, copyWithin: Array.prototype.copyWithin}; o.copyWithin(0, -1); o.at = Array.prototype.at; o.at(0)",
         "8"),
        ("var a = Object.freeze(Array.of(1)); a.copyWithin(0, 0)",
         "TypeError: Attempted to assign to readonly property."),
        ("var a = Object.freeze(Array.of()); a.copyWithin(0, 0)",
         "[]/0"),
        ("var a = Array.of(1, 2, 3); a.toReversed()",
         "[3,2,1]/3"),
        ("var a = Array.of(1, 2, 3); a.length = 4; a.toReversed()",
         "[undefined,3,2,1]/4"),
        ("var o = {length: 3, 0: 1, 2: 3, toReversed: Array.prototype.toReversed}; o.toReversed()",
         "[3,undefined,1]/3"),
        ("var o = {length: 4294967296, toReversed: Array.prototype.toReversed}; o.toReversed()",
         "RangeError: Array length must be a positive integer of safe magnitude."),
        ("var a = Object.freeze(Array.of(1, 2)); a.toReversed()",
         "[2,1]/2"),
        ("var a = Array.of(1, 2, 3); a.toSpliced(1, 1, 7, 8)",
         "[1,7,8,3]/4"),
        ("var a = Array.of(1, 2, 3); a.toSpliced(1, 1, 7, 8); a",
         "[1,2,3]/3"),
        ("var a = Array.of(1, 2, 3); a.toSpliced()",
         "[1,2,3]/3"),
        ("var a = Array.of(1, 2, 3); a.toSpliced(1)",
         "[1]/1"),
        ("var a = Array.of(1, 2, 3); a.length = 5; a.toSpliced(0, 1)",
         "[2,3,undefined,undefined]/4"),
        ("var o = {length: 9007199254740991, toSpliced: Array.prototype.toSpliced}; o.toSpliced(0, 0, 1)",
         "TypeError: Array length exceeds 2**53 - 1"),
        ("var o = {length: 4294967296, toSpliced: Array.prototype.toSpliced}; o.toSpliced(0, 0)",
         "RangeError: Array length must be a positive integer of safe magnitude."),
        ("var a = Array.of(1, 2, 3); a.with(1, 9)",
         "[1,9,3]/3"),
        ("var a = Array.of(1, 2, 3); a.with(-1, 9)",
         "[1,2,9]/3"),
        ("var a = Array.of(1, 2, 3); a.with(1.5, 9)",
         "[1,9,3]/3"),
        ("var a = Array.of(1, 2, 3); a.with(3, 9)",
         "RangeError: Array index out of range"),
        ("var a = Array.of(1, 2, 3); a.with(-4, 9)",
         "RangeError: Array index out of range"),
        ("var a = Array.of(1, 2, 3); a.length = 4; a.with(0, 0)",
         "[0,2,3,undefined]/4"),
        ("var o = {length: 4294967296, with: Array.prototype.with}; o.with(0, 1)",
         "RangeError: Array length must be a positive integer of safe magnitude."),
        ("var o = {length: 4294967296, with: Array.prototype.with}; o.with(4294967296, 1)",
         "RangeError: Array index out of range"),
        ("var a = Object.freeze(Array.of(1, 2)); a.with(0, 5)",
         "[5,2]/2"),
        ("var a = Array.of(1, 2, 3); a.at(0)",
         "1"),
        ("var a = Array.of(1, 2, 3); a.at(-1)",
         "3"),
        ("var a = Array.of(1, 2, 3); a.at(3)",
         "undefined"),
        ("var a = Array.of(1, 2, 3); a.at(-4)",
         "undefined"),
        ("var a = Array.of(1, 2, 3); a.at(1.9)",
         "2"),
        ("var a = Array.of(1, 2, 3); a.at(NaN)",
         "1"),
        ("var a = Array.of(1, 2, 3); a.at(Infinity)",
         "undefined"),
        ("var a = Array(3); a.at(1)",
         "undefined"),
        ("var o = {length: 9007199254740991, 9007199254740990: 5, at: Array.prototype.at}; o.at(-1)",
         "5"),
        ("var o = {length: 9007199254740992, 9007199254740990: 5, at: Array.prototype.at}; o.at(-1)",
         "5"),
        ("var o = {length: 4294967297, 4294967296: 6, at: Array.prototype.at}; o.at(-1)",
         "6"),
        ("var o = {length: 2, 0: 1, at: Array.prototype.at, get 1() { return 77 }}; o.at(1)",
         "77"),
    ]

    var rt: JustRuntime!
    var cx: JustContext!
    override func setUp() { rt = JustRuntime(); cx = rt.newContext() }
    override func tearDown() { cx = nil; rt.teardown(); rt = nil }

    // MARK: rendering (the Swift twin of the JS `show`)

    func fmt(_ v: JustValue) -> String {
        if v.isObj { return justIsCallable(cx.h, v) ? "fn" : "obj" }
        let s = justToString(cx.h, v)
        if s.isException { let e = cx.takeException(); cx.release(e); return "?" }
        defer { cx.release(s) }
        return cx.string(of: s) ?? "?"
    }
    func show(_ v: JustValue) -> String {
        guard v.isObj else { return fmt(v) }
        let h = cx.h, o = v.objPtr
        let lv = justGet(h, o, JA.length)
        defer { cx.release(lv) }
        guard lv.isNumber else { return "obj" }
        let n = lv.number
        var parts: [String] = []
        var i: Int64 = 0
        while Double(i) < n && i < 60 {
            if justHas(h, o, justArrKey(h, i)) == 1 {
                let e = justArrGet(h, o, i); parts.append(fmt(e)); cx.release(e)
            } else { parts.append("_") }
            i += 1
        }
        return "[" + parts.joined(separator: ",") + "]/" + fmt(lv)
    }
    func errorText() -> String {
        let e = cx.takeException(); defer { cx.release(e) }
        if let t = justErrorType(e) {
            let m = cx.get(e, "message"); defer { cx.release(m) }
            return justErrorTypeName(t) + ": " + (cx.string(of: m) ?? "?")
        }
        return "throw:" + fmt(e)
    }

    func testJSCases() {
        var ran = 0, skipped = 0
        for (src, want) in Self.jsCases {
            let c = rt.newContext()
            let v = c.eval(source: src, filename: "case.js")
            if v.isException {
                let e = c.takeException()
                let m = e.isObj ? c.get(e, "message") : JustValue.undefined
                let text = c.string(of: m) ?? ""
                c.release(m)
                if text.hasPrefix("Just: unsupported") { c.release(e); skipped += 1; continue }
                _ = justThrowValue(c.h, e)
                XCTAssertEqual(errorText(), want, src)
            } else {
                XCTAssertEqual(show(v), want, src)
                c.release(v)
            }
            ran += 1
        }
        print("ArrayMutateTests: \(ran) JS cases ran, \(skipped) skipped (compiler)")
        XCTAssertGreaterThan(ran, 200)
    }

    // MARK: runtime-API layer

    func arrayFn(_ name: String) -> JustValue {
        let a = cx.get(cx.global, "Array"); let p = cx.get(a, "prototype"); defer { cx.release(a); cx.release(p) }
        return cx.get(p, name)
    }

    func testNullishThisTexts() {
        // Array.prototype[m].call(null): jsc (C++ methods: "<v> is not an object", JS builtins: "requires that |this| ...").
        let plain = ["push", "pop", "shift", "unshift", "splice", "sort", "reverse"]
        let named = ["fill", "copyWithin", "toReversed", "toSorted", "toSpliced", "with", "at"]
        for m in plain + named {
            let f = arrayFn(m)
            for this in [JustValue.null, .undefined] {
                let r = cx.call(f, this: this, args: [])
                XCTAssertTrue(r.isException, m)
                let v = this.isNull ? "null" : "undefined"
                let want = plain.contains(m) ? "TypeError: \(v) is not an object"
                                             : "TypeError: Array.prototype.\(m) requires that |this| not be null or undefined"
                XCTAssertEqual(errorText(), want, m)
            }
            cx.release(f)
        }
        // A primitive `this` is boxed: Array.prototype.push.call(1) -> 0 (jsc), Array.prototype.at.call(5, 0) -> undefined.
        let push = arrayFn("push"); let r = cx.call(push, this: .int(1), args: [])
        XCTAssertEqual(show(r), "0"); cx.release(push)
    }

    /// The comparator call sequence for one input, logged from a native comparator (jsc's sequences below were
    /// captured with `a.sort((x, y) => { log.push(x + ':' + y); return x - y })`).
    func sortLog(_ values: [Int], _ name: String = "sort") -> String {
        var log: [String] = []
        let cmp = cx.makeFunction(name: "cmp", length: 2) { c, _, args in
            log.append("\(args[0].int32):\(args[1].int32)")
            return .int(args[0].int32 - args[1].int32)
        }
        let a = cx.makeArray(values.map { JustValue.int(Int32($0)) })
        let f = arrayFn(name)
        let r = cx.call(f, this: a, args: [cmp])
        let out = show(r)
        cx.release(r); cx.release(f); cx.release(a); cx.release(cmp)
        return log.joined(separator: " ") + " => " + out
    }

    func testSortCallSequenceMatchesJSC() {
        XCTAssertEqual(sortLog([3, 1, 2]), "1:3 2:3 2:1 => [1,2,3]/3")
        XCTAssertEqual(sortLog([5, 4, 3, 2, 1]), "4:5 3:5 3:4 2:4 2:3 1:4 1:3 1:2 => [1,2,3,4,5]/5")
        XCTAssertEqual(sortLog([1, 2, 3, 4, 5, 6, 7, 8]), "2:1 3:2 4:3 5:4 6:5 7:6 8:7 => [1,2,3,4,5,6,7,8]/8")
        XCTAssertEqual(sortLog([8, 7, 6, 5, 4, 3, 2, 1]),
                       "7:8 7:8 6:8 6:7 5:7 5:6 4:7 4:6 4:5 3:6 3:5 3:4 2:6 2:4 2:3 1:5 1:3 1:2 => [1,2,3,4,5,6,7,8]/8")
        XCTAssertEqual(sortLog([2, 1, 4, 3, 6, 5, 8, 7, 9]),
                       "1:2 1:2 4:2 3:2 3:4 6:3 6:4 5:3 5:6 5:4 8:4 8:6 7:4 7:6 7:8 9:5 9:7 9:8 => [1,2,3,4,5,6,7,8,9]/9")
        XCTAssertEqual(sortLog([3, 1, 2], "toSorted"), "1:3 2:3 2:1 => [1,2,3]/3")
    }

    func testThrowingComparatorLeavesArrayAndLeaksNothing() {
        let before = rt.stats.liveObjects
        let a = cx.makeArray([.int(3), .int(2), .int(1)])
        let boom = cx.makeFunction(name: "boom", length: 2) { c, _, _ in c.throwTypeError("cmp") }
        let f = arrayFn("sort")
        XCTAssertTrue(cx.call(f, this: a, args: [boom]).isException)
        XCTAssertEqual(errorText(), "TypeError: cmp")
        XCTAssertEqual(show(a), "[3,2,1]/3")
        for m in ["splice", "toSorted", "toSpliced", "toReversed", "with"] {
            let g = arrayFn(m)
            let r = cx.call(g, this: a, args: [.int(0), .int(1)])
            if r.isException { cx.release(cx.takeException()) } else { cx.release(r) }
            cx.release(g)
        }
        cx.release(f); cx.release(boom); cx.release(a)
        XCTAssertEqual(rt.stats.liveObjects, before)
    }

    func testArrayPrototypeIsAnArray() {
        let a = cx.get(cx.global, "Array"); let p = cx.get(a, "prototype"); defer { cx.release(a); cx.release(p) }
        XCTAssertTrue(cx.isArray(p))
        XCTAssertEqual(cx.arrayLength(p), 0)
    }

    // MARK: PERF-FILL

    /// PERF-FILL: fill over a dense Array's element block, and each guard sending it to the generic Set loop (index
    /// setters / read-only / data properties on the prototypes, proxy / typed array / null prototypes, frozen, sealed,
    /// non-extensible, accessor elements, sparse arrays, array-likes, valueOf side effects). Expected text from jsc.
    func testFillFastPathMatchesJsc() {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden")
        func read(_ n: String) -> String { try! String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8) }
        let v = cx.eval(source: read("arrayfill.js"), filename: "arrayfill.js")
        if v.isException {
            let e = cx.takeException(); defer { cx.release(e) }
            return XCTFail("THROW " + (cx.string(of: e) ?? "?"))
        }
        defer { cx.release(v) }
        let got = (cx.string(of: v) ?? "?").split(separator: "\n", omittingEmptySubsequences: false)
        let want = read("arrayfill.jsc.txt").split(separator: "\n", omittingEmptySubsequences: true)
        XCTAssertEqual(got.count, want.count)
        XCTAssertGreaterThan(want.count, 40)
        for (g, w) in zip(got, want) { XCTAssertEqual(String(g), String(w)) }
    }

    /// The fast fill itself: taken / refused as documented, element kind and count kept right, references balanced.
    func testFillDenseKindsCountsAndReferences() {
        let h = cx.h
        func arr(_ src: String) -> JustValue { cx.eval(source: src, filename: "a.js") }
        let a = arr("new Array(6)"); defer { cx.release(a) }
        XCTAssertTrue(justArrayFillDense(h, a.objPtr, 0, 4, .int(3)))
        XCTAssertEqual(justElemCount(a.objPtr), 4)
        XCTAssertEqual(a.objPtr.pointee.u32, 6)
        XCTAssertEqual(justElemKind(a.objPtr), JustElemKind.ints)
        XCTAssertTrue(justArrayFillDense(h, a.objPtr, 4, 6, .double(1.5)))
        XCTAssertEqual(justElemKind(a.objPtr), JustElemKind.numbers)
        XCTAssertEqual(justElemCount(a.objPtr), 6)
        let s = cx.string("a fresh string value"); defer { cx.release(s) }
        let rc = s.cellRC.pointee
        XCTAssertTrue(justArrayFillDense(h, a.objPtr, 1, 5, s))
        XCTAssertEqual(justElemKind(a.objPtr), JustElemKind.values)
        XCTAssertEqual(s.cellRC.pointee, rc + 4)
        XCTAssertTrue(justArrayFillDense(h, a.objPtr, 0, 6, .null))
        XCTAssertEqual(s.cellRC.pointee, rc)                                     // the old elements were released
        XCTAssertFalse(justArrayFillDense(h, a.objPtr, 0, 7, .int(1)))            // past length
        XCTAssertFalse(justArrayFillDense(h, a.objPtr, 3, 3, .int(1)))            // empty range
        let b = arr("var b = [1]; b.length = 5; b"); defer { cx.release(b) }
        XCTAssertFalse(justArrayFillDense(h, b.objPtr, 3, 5, .int(1)))            // would leave a gap after the prefix
        XCTAssertEqual(justElemCount(b.objPtr), 1)
        let c = arr("Object.preventExtensions([1, 2, , 4])"); defer { cx.release(c) }
        XCTAssertTrue(justArrayFillDense(h, c.objPtr, 0, 2, .int(9)))             // only existing elements: allowed
        XCTAssertFalse(justArrayFillDense(h, c.objPtr, 0, 4, .int(9)))            // a hole on a non-extensible array
        let d = arr("var d = []; d[5000000] = 1; d"); defer { cx.release(d) }
        XCTAssertTrue(justElemIsDict(d.objPtr))
        XCTAssertFalse(justArrayFillDense(h, d.objPtr, 0, 3, .int(1)))            // dictionary elements
        let o = arr("({length: 3})"); defer { cx.release(o) }
        XCTAssertFalse(justArrayFillDense(h, o.objPtr, 0, 3, .int(1)))            // not an Array
        XCTAssertTrue(justProtoChainHasNoIndexKeys(h, a.objPtr))
        let e = arr("Object.prototype[7] = 1; new Array(2)"); defer { cx.release(e) }
        XCTAssertFalse(justProtoChainHasNoIndexKeys(h, e.objPtr))
        XCTAssertFalse(justArrayFillDense(h, e.objPtr, 0, 2, .int(1)))
        cx.release(arr("delete Object.prototype[7]"))
        XCTAssertTrue(justProtoChainHasNoIndexKeys(h, e.objPtr))
        XCTAssertTrue(justArrayFillDense(h, e.objPtr, 0, 2, .int(1)))
    }

    func testFillLeaksNothing() {
        let src = """
        (() => {
            let n = 0;
            for (let i = 0; i < 20; i++) {
                const a = new Array(50).fill({i});
                a.fill('s' + i, 10, 30); a.fill([i], 20); a.fill(i); a.fill(i + 0.5, 5);
                const b = [{}, {}, , {}]; b.fill(a, 1); b.fill(null);
                n += a.length + b.length + new Array(8).fill().map((_, k) => k).length;
            }
            return n;
        })()
        """
        func once() -> String {
            let v = cx.eval(source: src, filename: "leak.js")
            if v.isException { cx.release(cx.takeException()); return "THROW" }
            defer { cx.release(v) }
            return cx.string(of: v) ?? "?"
        }
        XCTAssertEqual(once(), "1240")
        let before = rt.stats.liveObjects, payloads = justPayloadLive
        XCTAssertEqual(once(), "1240")
        XCTAssertEqual(rt.stats.liveObjects, before)
        XCTAssertEqual(justPayloadLive, payloads)
    }
}
