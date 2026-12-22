// lodash: collections, deep clone / merge, templates (Function constructor) and timers.
var users = [{ user: 'barney', age: 36, tags: ['a', 'b'] }, { user: 'fred', age: 40, tags: ['b'] }, { user: 'pebbles', age: 1, tags: [] }];
out(_.VERSION);
out(JSON.stringify(_.chunk([1, 2, 3, 4, 5], 2)));
out(JSON.stringify(_.groupBy(users, function (u) { return u.age > 30 ? 'old' : 'young'; })));
out(_.map(_.sortBy(users, ['age']), 'user').join());
out(JSON.stringify(_.merge({ a: { b: 1, list: [1] } }, { a: { c: 2, list: [undefined, 2] } })));
var deep = _.cloneDeep(users); deep[0].tags.push('z'); out(users[0].tags.length + '/' + deep[0].tags.length);
out(_.template('hello <%= user %>, you are <%- age %><% if (age > 30) { %> (old)<% } %>')(users[1]));
out(_.chain(users).flatMap('tags').uniq().join('|').value());
out(_.kebabCase('fooBar BazQux') + ' ' + _.camelCase('--foo-bar--') + ' ' + _.padStart(_.toString(7), 3, '0'));
out(String(_.isEqual({ a: [1, { b: 2 }] }, { a: [1, { b: 2 }] })) + _.get({ a: [{ b: { c: 3 } }] }, 'a[0].b.c') + _.sumBy(users, 'age'));
var calls = 0; var d = _.debounce(function () { calls++; out('debounced ' + calls); }, 50); d(); d(); d();
var t = _.throttle(function (x) { out('throttled ' + x); }, 100); t(1); t(2); t(3);
setTimeout(function () { out('curry ' + _.curry(function (a, b, c) { return a + b + c; })(1)(2)(3) + ' memo ' + _.memoize(function (n) { return n * 2; })(21)); }, 500);
