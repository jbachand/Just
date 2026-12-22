// MISC-02 test prelude (Array.fromAsync / protector cases): `log` is the case's output; ticks(log, n) queues n
// chained reactions t1..tn (the microtask clock), fin(log, p) logs p's settlement, al(log, n) an array-like whose
// length and index reads are logged.
function ticks(log, n){ var p = Promise.resolve(); for (let i = 1; i <= n; i++) { p = p.then(function(){ log.push('t' + i) }) } }
function fin(log, p){ p.then(function(v){ log.push('ok:' + JSON.stringify(v) + (Array.isArray(v) ? 'A' : '')) }, function(e){ log.push('err:' + (e && e.name) + ':' + (e && e.message)) }) }
function al(log, n){ var o = {get length(){ log.push('len'); return n }}; for (let i = 0; i < n; i++) Object.defineProperty(o, i, {get: function(){ log.push('g' + i); return i * 10 }}); return o }
