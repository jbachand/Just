// PostHog headless: init, capture, identify, groups, super properties, feature flag overrides, opt-out, the
// request queue (fetch / XHR / sendBeacon stubbed: no network; only the request shapes are recorded).
var sent = [];
function shape(u, m, b) { var p = String(u).split('?')[0]; sent.push((m || 'GET') + ' ' + p + (b == null ? '' : ' +body')); }
globalThis.fetch = function (u, o) { shape(u, o && o.method, o && o.body); return Promise.resolve({ ok: true, status: 200, text: function () { return Promise.resolve('{}'); }, json: function () { return Promise.resolve({}); } }); };
if (typeof navigator == 'object') navigator.sendBeacon = function (u, b) { shape(u, 'BEACON', b); return true; };
var seenEvents = [];
posthog.init('phc_testtoken', { api_host: 'https://ph.invalid', autocapture: false, capture_pageview: false, capture_pageleave: false,
  disable_session_recording: true, advanced_disable_decide: true, advanced_disable_flags: true, persistence: 'memory',
  bootstrap: { distinctID: 'boot-1' }, request_batching: true,
  before_send: function (ev) { if (ev) seenEvents.push(ev.event + ':' + Object.keys(ev.properties).filter(function (k) { return k[0] != '$'; }).sort().join('+')); return ev; },
  loaded: function (ph) { out('loaded ' + typeof ph.capture + ' ' + ph.get_distinct_id()); } });
out('init ' + posthog.__loaded + ' ' + posthog.config.api_host + ' ' + posthog.config.token + ' ' + typeof posthog.version);
var r = posthog.capture('checkout', { plan: 'pro', n: 3 }); out('capture ' + r.event + ' ' + r.properties.plan + ' ' + r.properties.token + ' ' + r.properties.distinct_id);
posthog.register({ app: 'native', build: 7 }); posthog.register_once({ app: 'ignored', first: true });
out('super ' + posthog.get_property('app') + ' ' + posthog.get_property('build') + ' ' + posthog.get_property('first'));
posthog.identify('user-42', { email: 'a@b.test' }, { first_seen: 'x' }); out('identify ' + posthog.get_distinct_id());
posthog.group('company', 'acme', { tier: 'gold' }); out('groups ' + JSON.stringify(posthog.getGroups()));
posthog.featureFlags.overrideFeatureFlags({ flags: { 'new-ui': true, variant: 'b' } });
out('flags ' + posthog.isFeatureEnabled('new-ui') + ' ' + posthog.getFeatureFlag('variant') + ' ' + posthog.getFeatureFlag('missing'));
posthog.capture('after_identify', { step: 2 });
posthog.opt_out_capturing(); out('opted out ' + posthog.has_opted_out_capturing() + ' ' + typeof posthog.capture('dropped'));
posthog.opt_in_capturing(); out('opted in ' + posthog.has_opted_in_capturing());
posthog.unregister('build'); posthog.reset(); out('reset ' + (posthog.get_distinct_id() != 'user-42') + ' ' + posthog.get_property('build'));
setTimeout(function () { out('events ' + seenEvents.join(' | ')); out('requests ' + sent.sort().join(' | ')); }, 8000);
