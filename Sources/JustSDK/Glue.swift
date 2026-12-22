// Glue.swift — the script side of the bridge.
//
// One function, evaluated once per page. It receives the native `emit(kind, token, payload)` function as an argument
// and returns an object of helpers that only native code holds: nothing is added to the page's global object except
// `JustBridge` (the documented way for a script to talk to the app) and whatever the app registers itself
// (`webkit.messageHandlers.<name>`, exposed functions). Payloads cross as JSON text.

nonisolated let webSDKGlueSource = #"""
(function (emit) {
  'use strict';
  var g = globalThis;

  function describeError(e) {
    if (e && typeof e === 'object') {
      return {
        name: String(e.name || 'Error'),
        message: String(e.message === undefined ? '' : e.message),
        stack: typeof e.stack === 'string' ? e.stack : '',
        url: typeof e.sourceURL === 'string' ? e.sourceURL : '',
        line: typeof e.line === 'number' ? e.line : 0,
        column: typeof e.column === 'number' ? e.column : 0
      };
    }
    return { name: 'Error', message: String(e), stack: '', url: '', line: 0, column: 0 };
  }

  // Plain JSON first; a value JSON cannot take (a cycle, a BigInt) goes through the lossy replacer.
  function toJSON(v) {
    if (v === undefined) return 'null';
    if (v instanceof Error) return JSON.stringify(describeError(v));
    var s;
    try {
      s = JSON.stringify(v);
    } catch (first) {
      var path = [];
      try {
        s = JSON.stringify(v, function (key, value) {
          if (typeof value === 'bigint') return String(value);
          if (value && typeof value === 'object') {
            while (path.length && path[path.length - 1] !== this) path.pop();
            if (path.indexOf(value) >= 0) return undefined;
            path.push(value);
          }
          return value;
        });
      } catch (second) {
        try { s = JSON.stringify(String(v)); } catch (third) { s = 'null'; }
      }
    }
    return s === undefined ? 'null' : s;
  }

  function target(name) {
    if (name === 'window') return g;
    if (name === 'document') return g.document;
    if (name === 'body') return g.document.body;
    return g.document.querySelector(name);
  }

  var eventFields = ['detail', 'data', 'origin', 'lastEventId', 'key', 'oldValue', 'newValue', 'url', 'message',
                     'filename', 'lineno', 'colno', 'reason', 'persisted', 'state', 'oldURL', 'newURL', 'code',
                     'wasClean', 'loaded', 'total'];
  function eventInfo(ev) {
    var o = { type: ev.type, timeStamp: ev.timeStamp };
    for (var i = 0; i < eventFields.length; i++) {
      var f = eventFields[i];
      if (f in ev) { var v = ev[f]; if (typeof v !== 'function') o[f] = v; }
    }
    return o;
  }

  function settle(token, v) {
    if (v && (typeof v === 'object' || typeof v === 'function') && typeof v.then === 'function') {
      v.then(function (r) { emit('resolve', token, toJSON(r)); },
             function (e) { emit('reject', token, toJSON(describeError(e))); });
      return undefined;
    }
    return toJSON(v);
  }

  var listeners = {};

  g.addEventListener('error', function (ev) {
    var info = ev.error ? describeError(ev.error) : { name: 'Error', message: String(ev.message || ''), stack: '' };
    if (!info.url) info.url = String(ev.filename || '');
    if (!info.line) info.line = ev.lineno || 0;
    if (!info.column) info.column = ev.colno || 0;
    if (!info.message && ev.message) info.message = String(ev.message);
    emit('error', '', JSON.stringify(info));
  });
  g.addEventListener('unhandledrejection', function (ev) {
    emit('rejection', '', JSON.stringify(describeError(ev.reason)));
  });

  // The neutral bridge: a script that knows it runs under Just posts to the app with it.
  Object.defineProperty(g, 'JustBridge', {
    value: Object.freeze({
      postMessage: function (name, body) { emit('message', String(name), toJSON(body)); }
    }),
    writable: false, enumerable: false, configurable: true
  });

  return {
    toJSON: toJSON,
    settle: settle,
    parse: function (json) { return JSON.parse(json); },

    loadScript: function (token, url, text, attributesJSON, isModule) {
      var d = g.document;
      var s = d.createElement('script');
      var attributes = JSON.parse(attributesJSON);
      for (var k in attributes) s.setAttribute(k, attributes[k]);
      if (isModule) s.type = 'module';
      var parent = d.head || d.documentElement;
      if (url !== null) {
        s.async = false;
        s.onload = function () { emit('script', token, 'true'); };
        s.onerror = function () { emit('script', token, 'false'); };
        s.src = url;
        parent.appendChild(s);
      } else {
        s.text = text;
        parent.appendChild(s);
        emit('script', token, 'true');
      }
    },

    listen: function (token, targetName, type) {
      var t = target(targetName);
      if (!t) throw new Error('No event target matches ' + targetName);
      var fn = function (ev) { emit('event', token, toJSON(eventInfo(ev))); };
      listeners[token] = [t, type, fn];
      t.addEventListener(type, fn);
    },
    unlisten: function (token) {
      var l = listeners[token];
      if (l) { l[0].removeEventListener(l[1], l[2]); delete listeners[token]; }
    },
    dispatch: function (targetName, type, detailJSON) {
      var t = target(targetName);
      if (!t) throw new Error('No event target matches ' + targetName);
      return t.dispatchEvent(new CustomEvent(type, { detail: JSON.parse(detailJSON), bubbles: true, cancelable: true }));
    },

    call: function (token, path, argsJSON) {
      var parts = path.split('.'), self = g, fn = g;
      for (var i = 0; i < parts.length; i++) {
        self = fn;
        fn = fn === undefined || fn === null ? undefined : fn[parts[i]];
      }
      if (typeof fn !== 'function') throw new TypeError(path + ' is not a function');
      return settle(token, fn.apply(self, JSON.parse(argsJSON)));
    },

    installHandler: function (name) {
      var wk = g.webkit || (g.webkit = {});
      var handlers = wk.messageHandlers || (wk.messageHandlers = {});
      handlers[name] = { postMessage: function (body) { emit('message', name, toJSON(body)); } };
    },

    // `native(argsJSON)` returns JSON text; the page sees an ordinary function.
    expose: function (path, native) {
      var parts = path.split('.'), holder = g;
      for (var i = 0; i < parts.length - 1; i++) {
        var next = holder[parts[i]];
        if (next === undefined || next === null) next = holder[parts[i]] = {};
        holder = next;
      }
      holder[parts[parts.length - 1]] = function () {
        var r = native(toJSON(Array.prototype.slice.call(arguments)));
        return r === undefined ? undefined : JSON.parse(r);
      };
    },

    // HTML "report an exception": the page's listeners (and window.onerror) run, then the listener above reports it.
    reportError: function (e) {
      var info = describeError(e);
      var isError = e && typeof e === 'object' && e.name !== undefined;
      g.dispatchEvent(new ErrorEvent('error', {
        message: isError ? (info.message ? info.name + ': ' + info.message : info.name) : String(e),
        filename: info.url, lineno: info.line, colno: info.column, error: e, cancelable: true
      }));
    },

    setOnline: function (online) {
      g.dispatchEvent(new Event(online ? 'online' : 'offline'));
    }
  };
})
"""#
