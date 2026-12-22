// Differential corpus generator: run under jsc; prints the cases with jsc's answers as JSON.
var cases = [];
function err(e) { return { err: e.name + ": " + e.message }; }
function add(c, f) { try { c.exp = f(); } catch (e) { c.exp = err(e); } cases.push(c); }
var T = 'timeZone';
// ---- NumberFormat
var nums = [0, 1, -1, 2.5, 0.5, 1234.5, -1234.567, 1234567.891, 0.000123, 999999, 1e21, 12345, 0.256, 5015, 1.005, 99.995, NaN, Infinity, -Infinity, -0];
var nlocs = ['en-US', 'de-DE', 'fr-FR', 'ja-JP', 'en-IN', 'es-ES', 'pt-BR', 'ar-EG', 'ru-RU'];
var nopts = [
  {}, { useGrouping: false }, { minimumFractionDigits: 2 }, { maximumFractionDigits: 0 },
  { minimumSignificantDigits: 3, maximumSignificantDigits: 5 }, { maximumSignificantDigits: 2 },
  { style: 'percent' }, { style: 'percent', minimumFractionDigits: 1 },
  { style: 'currency', currency: 'USD' }, { style: 'currency', currency: 'EUR' }, { style: 'currency', currency: 'JPY' },
  { style: 'currency', currency: 'USD', currencyDisplay: 'code' }, { style: 'currency', currency: 'USD', currencyDisplay: 'name' },
  { style: 'currency', currency: 'USD', currencySign: 'accounting' }, { style: 'currency', currency: 'CAD', currencyDisplay: 'narrowSymbol' },
  { notation: 'compact' }, { notation: 'compact', compactDisplay: 'long' }, { notation: 'scientific' }, { notation: 'engineering' },
  { signDisplay: 'always' }, { signDisplay: 'never' }, { signDisplay: 'exceptZero' }, { signDisplay: 'negative' },
  { minimumIntegerDigits: 3 }, { maximumFractionDigits: 0, roundingMode: 'floor' }, { maximumFractionDigits: 0, roundingMode: 'halfEven' },
  { maximumFractionDigits: 1, roundingMode: 'ceil' }, { useGrouping: 'min2' },
  { style: 'unit', unit: 'kilometer' }, { style: 'unit', unit: 'kilobyte', unitDisplay: 'long' }, { style: 'unit', unit: 'hour', unitDisplay: 'narrow' },
  { style: 'unit', unit: 'celsius' }, { style: 'unit', unit: 'percent' }, { style: 'unit', unit: 'day', unitDisplay: 'long' },
  { style: 'unit', unit: 'mile-per-hour', unitDisplay: 'long' }, { style: 'unit', unit: 'bit', unitDisplay: 'long', notation: 'scientific' },
];
nopts.forEach(function (o, oi) {
  nlocs.forEach(function (l, li) {
    // full cross for en-US; a rotating subset of numbers elsewhere keeps the corpus a few hundred.
    var vs = l === 'en-US' ? nums : [nums[(oi + li) % nums.length], nums[(oi * 3 + li * 5 + 1) % nums.length]];
    vs.forEach(function (v) {
      add({ k: 'nf', loc: l, o: o, v: v }, function () { return new Intl.NumberFormat(l, o).format(v); });
    });
  });
});
['en-US', 'de-DE'].forEach(function (l) {
  nopts.slice(0, 28).forEach(function (o) {
    add({ k: 'nfp', loc: l, o: o, v: -1234.5 }, function () {
      return new Intl.NumberFormat(l, o).formatToParts(-1234.5).map(function (p) { return p.type + ':' + p.value; }).join('|');
    });
  });
});
nopts.forEach(function (o) {
  add({ k: 'nfro', loc: 'en-US', o: o }, function () {
    var r = new Intl.NumberFormat('en-US', o).resolvedOptions(); return Object.keys(r).map(function (k) { return k + '=' + r[k]; }).join('|');
  });
});
// ---- NumberFormat errors
[
  { style: 'bogus' }, { style: 'currency', currency: 'US' }, { style: 'currency' }, { style: 'unit' }, { style: 'unit', unit: 'furlong' },
  { minimumIntegerDigits: 0 }, { minimumFractionDigits: 101 }, { minimumFractionDigits: 5, maximumFractionDigits: 2 },
  { maximumSignificantDigits: 22 }, { minimumSignificantDigits: 5, maximumSignificantDigits: 2 }, { notation: 'weird' },
  { signDisplay: 'weird' }, { currencyDisplay: 'weird' }, { useGrouping: 'weird' }, { roundingMode: 'weird' },
  { unitDisplay: 'x' }, { compactDisplay: 'x' }, { currencySign: 'x' }, { minimumFractionDigits: -1 },
].forEach(function (o) { add({ k: 'nf', loc: 'en', o: o, v: 1 }, function () { return new Intl.NumberFormat('en', o).format(1); }); });
add({ k: 'nf', loc: 'en_US', o: {}, v: 1 }, function () { return new Intl.NumberFormat('en_US').format(1); });
// ---- DateTimeFormat
var D = Date.UTC;
var dates = [D(2026, 8, 20, 18, 5, 9), D(2026, 0, 1, 0, 0, 0), D(2026, 9, 6, 12, 0, 0), D(1999, 11, 31, 23, 59, 59, 999), D(2024, 1, 29, 12, 30, 0), 0];
var dlocs = ['en-US', 'en-GB', 'de-DE', 'fr-FR', 'ja-JP', 'es-ES', 'ar-EG'];
var zones = ['UTC', 'America/New_York', 'Asia/Kolkata', 'Europe/Berlin'];
var dopts = [
  {}, { dateStyle: 'short' }, { dateStyle: 'medium' }, { dateStyle: 'long' }, { dateStyle: 'full' },
  { timeStyle: 'short' }, { timeStyle: 'medium' }, { timeStyle: 'long' }, { timeStyle: 'full' },
  { dateStyle: 'medium', timeStyle: 'short' }, { dateStyle: 'full', timeStyle: 'long' },
  { month: 'short', day: 'numeric' }, { weekday: 'long', year: 'numeric', month: 'long', day: 'numeric' },
  { year: '2-digit', month: '2-digit', day: '2-digit' }, { month: 'long' }, { year: 'numeric', month: 'short' },
  { hour: 'numeric' }, { hour: '2-digit', minute: '2-digit' }, { hour: 'numeric', minute: '2-digit', hour12: false },
  { hour: 'numeric', minute: '2-digit', hour12: true }, { hour: 'numeric', hourCycle: 'h23' }, { hour: 'numeric', minute: 'numeric', second: 'numeric' },
  { hour: 'numeric', minute: 'numeric', second: 'numeric', fractionalSecondDigits: 3 },
  { timeZoneName: 'short' }, { hour: 'numeric', timeZoneName: 'long' }, { hour: 'numeric', timeZoneName: 'shortOffset' },
  { era: 'short', year: 'numeric' }, { weekday: 'short' }, { hour: 'numeric', dayPeriod: 'long' },
  { dateStyle: 'short', hour12: false, timeStyle: 'short' },
];
dopts.forEach(function (o, oi) {
  dlocs.forEach(function (l, li) {
    var ds = l === 'en-US' ? dates : [dates[(oi + li) % dates.length], dates[(oi * 2 + li + 1) % dates.length]];
    ds.forEach(function (v, vi) {
      var z = zones[(oi + li + vi) % zones.length];
      var oo = Object.assign({}, o); oo.timeZone = z;
      add({ k: 'dtf', loc: l, o: oo, v: v }, function () { return new Intl.DateTimeFormat(l, oo).format(v); });
    });
  });
});
dopts.forEach(function (o, oi) {
  var oo = Object.assign({}, o); oo.timeZone = 'UTC';
  add({ k: 'dtfp', loc: 'en-US', o: oo, v: dates[0] }, function () {
    return new Intl.DateTimeFormat('en-US', oo).formatToParts(dates[0]).map(function (p) { return p.type + ':' + p.value; }).join('|');
  });
  add({ k: 'dtfro', loc: 'en-US', o: oo }, function () {
    var r = new Intl.DateTimeFormat('en-US', oo).resolvedOptions(); return Object.keys(r).map(function (k) { return k + '=' + r[k]; }).join('|');
  });
  add({ k: 'dtfr', loc: 'en-US', o: oo, v: dates[0], v2: dates[0] + 86400000 * 1.5 }, function () {
    return new Intl.DateTimeFormat('en-US', oo).formatRange(dates[0], dates[0] + 86400000 * 1.5);
  });
});
['en-US', 'en-GB', 'de-DE'].forEach(function (l) {
  [{}, { timeZone: 'UTC' }, { timeZone: 'UTC', hour12: false }, { timeZone: 'Asia/Tokyo', month: 'long', day: 'numeric', year: 'numeric' },
   { timeZone: 'UTC', hour: 'numeric' }, { timeZone: 'UTC', dateStyle: 'short' }, { timeZone: 'UTC', timeStyle: 'short' }].forEach(function (o) {
    dates.slice(0, 3).forEach(function (v) {
      ['s', 'd', 't'].forEach(function (m) {
        add({ k: 'dls', m: m, loc: l, o: o, v: v }, function () {
          var d = new Date(v); return m === 's' ? d.toLocaleString(l, o) : m === 'd' ? d.toLocaleDateString(l, o) : d.toLocaleTimeString(l, o);
        });
      });
    });
  });
});
// ---- DateTimeFormat errors
[{ timeZone: 'Not/AZone' }, { timeZone: 'PST' }, { dateStyle: 'weird' }, { month: 'weird' }, { hourCycle: 'h99' }, { weekday: 'x' },
 { year: 'x' }, { hour: 'x' }, { timeZoneName: 'x' }, { dateStyle: 'short', year: 'numeric' }, { fractionalSecondDigits: 5 },
 { timeZone: '+05:30' }, { timeZone: 'utc' }, { timeZone: 'america/new_york' }].forEach(function (o) {
  add({ k: 'dtfro', loc: 'en', o: o }, function () {
    var r = new Intl.DateTimeFormat('en', o).resolvedOptions(); return r.timeZone;
  });
});
add({ k: 'dls', m: 'd', loc: 'en', o: { timeStyle: 'short' }, v: 0 }, function () { return new Date(0).toLocaleDateString('en', { timeStyle: 'short' }); });
add({ k: 'dls', m: 't', loc: 'en', o: { dateStyle: 'short' }, v: 0 }, function () { return new Date(0).toLocaleTimeString('en', { dateStyle: 'short' }); });
// ---- Collator
var words = ['a', 'A', 'b', 'B', 'ä', 'z', 'résumé', 'resume', 'Resume', 'a-b', 'ab', 'a b', '10', '9', '1', 'item 10', 'item 9', '', 'é', 'e', 'E', 'ñ', 'n', 'ß', 'ss', '_x', '1a', 'Zebra', 'apple'];
var copts = [{}, { sensitivity: 'base' }, { sensitivity: 'accent' }, { sensitivity: 'case' }, { numeric: true }, { ignorePunctuation: true }, { caseFirst: 'upper' }, { usage: 'search' }];
['en', 'de', 'sv', 'fr'].forEach(function (l, li) {
  copts.forEach(function (o, oi) {
    for (var i = 0; i < words.length; i++) {
      var a = words[i], b = words[(i * 7 + oi * 3 + li + 1) % words.length];
      add({ k: 'col', loc: l, o: o, a: a, b: b }, function () { return new Intl.Collator(l, o).compare(a, b); });
    }
  });
});
[{ usage: 'x' }, { sensitivity: 'x' }, { caseFirst: 'x' }].forEach(function (o) {
  add({ k: 'col', loc: 'en', o: o, a: 'a', b: 'b' }, function () { return new Intl.Collator('en', o).compare('a', 'b'); });
});
// ---- PluralRules
var pv = [0, 1, 1.0, 1.5, 2, 3, 4, 5, 11, 12, 21, 22, 25, 100, 101, 1000000, 0.5];
['en', 'fr', 'de', 'ru', 'pl', 'ar', 'ja', 'cs', 'es', 'pt', 'he', 'ro', 'it', 'hi'].forEach(function (l) {
  ['cardinal', 'ordinal'].forEach(function (t) {
    pv.forEach(function (v) { add({ k: 'pr', loc: l, o: { type: t }, v: v }, function () { return new Intl.PluralRules(l, { type: t }).select(v); }); });
  });
});
add({ k: 'pr', loc: 'en', o: { minimumFractionDigits: 1 }, v: 1 }, function () { return new Intl.PluralRules('en', { minimumFractionDigits: 1 }).select(1); });
add({ k: 'pr', loc: 'en', o: { type: 'x' }, v: 1 }, function () { return new Intl.PluralRules('en', { type: 'x' }).select(1); });
['en', 'ru', 'ar', 'ja', 'fr'].forEach(function (l) {
  ['cardinal', 'ordinal'].forEach(function (t) {
    add({ k: 'prcat', loc: l, o: { type: t } }, function () { return new Intl.PluralRules(l, { type: t }).resolvedOptions().pluralCategories.join(','); });
  });
});
// ---- locales
['en_US', 'EN-us', 'zh-hant-tw', 'en-u-nu-arab', 'iw', 'e', 'en-', 'en-u', 'xx', 'en-a-bbb-a-ccc', 'de-DE-u-co-phonebk', 'i-klingon', 'ZH-latn-cn'].forEach(function (t) {
  add({ k: 'canon', t: t }, function () { return Intl.getCanonicalLocales(t).join(','); });
});
print(JSON.stringify(cases, function (k, v) {
  if (typeof v === 'number') {
    if (v !== v) return '#NaN';
    if (v === Infinity) return '#Infinity';
    if (v === -Infinity) return '#-Infinity';
    if (v === 0 && 1 / v < 0) return '#-0';
  }
  return v;
}));
