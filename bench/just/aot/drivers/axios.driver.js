// axios with a stub adapter: config merging, interceptors, transforms, errors. No network.
var api = axios.create({ baseURL: 'https://api.test/v1/', headers: { 'X-App': 'native' }, timeout: 500,
  adapter: function (config) {
    return new Promise(function (resolve, reject) {
      var res = { data: JSON.stringify({ echo: config.url, method: config.method, body: config.data || null }), status: config.url.indexOf('fail') >= 0 ? 500 : 200,
                  statusText: 'x', headers: { 'content-type': 'application/json' }, config: config, request: {} };
      setTimeout(function () { res.status == 200 ? resolve(res) : reject(new axios.AxiosError('Request failed with status code 500', 'ERR_BAD_RESPONSE', config, {}, res)); }, 10);
    });
  } });
api.interceptors.request.use(function (c) { c.headers.set('X-Trace', 'abc'); return c; });
api.interceptors.response.use(function (r) { r.data.seen = true; return r; });
out(axios.VERSION + ' ' + api.getUri({ url: 'users', params: { q: 'a b', tags: ['x', 'y'] } }));
api.get('users/7', { params: { full: 1 } }).then(function (r) { out('get ' + r.status + ' ' + JSON.stringify(r.data) + ' ' + r.config.headers.get('X-Trace') + r.config.headers.get('X-App')); });
api.post('items', { name: 'n', n: [1, 2] }).then(function (r) { out('post ' + JSON.stringify(r.data)); });
api.get('fail').catch(function (e) { out('err ' + axios.isAxiosError(e) + ' ' + e.code + ' ' + e.message + ' ' + e.response.status); });
var c = new AbortController(); api.get('slow', { signal: c.signal }).catch(function (e) { out('cancel ' + axios.isCancel(e) + ' ' + e.code); }); c.abort();
axios.all([api.get('a'), api.get('b')]).then(axios.spread(function (a, b) { out('all ' + a.data.echo + b.data.echo); }));
