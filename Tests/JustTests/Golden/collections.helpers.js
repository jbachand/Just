function it(n){ return iterable(function(){ var i = 0; return { next: function(){ i++; return i > n ? {done: true} : {done: false, value: i} }, return: function(){ log(-1); return {} } } }) }
function pr(n){ return iterable(function(){ var i = 0; return { next: function(){ i++; return i > n ? {done: true} : {done: false, value: arr(i, i * 10)} }, return: function(){ log(-1); return {} } } }) }
function sl(size, a){ return { size: size, has: function(v){ return contains(a, v) }, keys: function(){ var i = 0; return { next: function(){ return i < len(a) ? {done: false, value: at(a, i++)} : {done: true} }, return: function(){ log(-1); return {} } } } } }
function dumpS(s){ var o = 0; s.forEach(function(v){ log(v) }); return s.size }
function dumpM(m){ m.forEach(function(v, k){ log(k); log(v) }); return m.size }
