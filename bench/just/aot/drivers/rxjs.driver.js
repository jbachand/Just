var r = rxjs, o = rxjs.operators || rxjs;
r.of(1, 2, 3, 4).pipe(o.map(function (x) { return x * 2; }), o.filter(function (x) { return x > 2; }), o.toArray()).subscribe(function (v) { out('of ' + v.join()); });
r.interval(100).pipe(o.take(4), o.scan(function (a, b) { return a + b; }, 0)).subscribe({ next: function (v) { out('interval ' + v); }, complete: function () { out('interval done'); } });
var s = new r.BehaviorSubject('init'); var seen = [];
s.pipe(o.distinctUntilChanged()).subscribe(function (v) { seen.push(v); }); s.next('a'); s.next('a'); s.next('b'); out('subject ' + seen.join());
r.from(Promise.resolve(42)).pipe(o.mergeMap(function (v) { return r.timer(50).pipe(o.mapTo(v + 1)); })).subscribe(function (v) { out('promise ' + v); });
r.throwError(function () { return new Error('boom'); }).pipe(o.catchError(function (e) { return r.of('caught ' + e.message); })).subscribe(out);
r.combineLatest([r.of('x'), r.of('y', 'z')]).subscribe(function (v) { out('combine ' + v.join('')); });
r.zip(r.of(1, 2), r.of('a', 'b')).pipe(o.debounceTime(20)).subscribe(function (v) { out('zip ' + v.join('')); });
