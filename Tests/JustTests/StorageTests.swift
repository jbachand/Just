// StorageTests — BRG-12b. The Storage interface (localStorage / sessionStorage), StorageEvent and the storage-event
// broadcast (DOM/Storage.swift), WebKit's key order (Net/WebStorageOrder.swift, Golden/storage.order.txt), plus WPT webstorage basics as JS cases and the
// JeffJS StorageBridgeTests behaviours (origin isolation, quota, events to other documents, persistent store).

import XCTest
@testable import Just

final class StorageTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var host: JustWebStorageHost!
    private var h: JustHeapPtr { rt.heap }

    override func setUp() {
        JustStorageOrders.shared.forgetAll()
        var o = JustOptions(); o.globalScope = .window
        rt = JustRuntime(options: o)
        host = JustWebStorageHost(store: JustMemoryWebStorage(), sessionStore: JustMemoryWebStorage())
        ctx = rt.newContext()
        ctx.configureWebStorage(origin: "https://example.com", url: "https://example.com/", host: host)
    }
    override func tearDown() { ctx = nil; rt.teardown(); rt = nil; host = nil }

    private func run(_ src: String, in c: JustContext? = nil) -> String {
        let c = c ?? ctx!
        let v = c.eval(source: "(function(){ \(src) })()", filename: "t.js")
        defer { justFree(h, v) }
        if v.isException {
            let e = justTakeException(h); defer { justFree(h, e) }
            if e.isObj {                                   // DOMException too: "name: message"
                let n = c.get(e, "name"), m = c.get(e, "message")
                defer { justFree(h, n); justFree(h, m) }
                return (c.string(of: n) ?? "?") + ": " + (c.string(of: m) ?? "")
            }
            return justErrorText(h, e)
        }
        return "OK " + (c.string(of: v) ?? "?")
    }

    /// Interface facts and texts. Web-API texts come from JeffJS / the app (JeffJSStorageBridge "The quota has been
    /// exceeded.", the app's "The operation is insecure."); binding texts from the DOM-14 runtime.
    func testInterfaceSurface() {
        XCTAssertEqual(run("return Object.getOwnPropertyNames(Storage.prototype).join()"),
                       "OK constructor,length,key,getItem,setItem,removeItem,clear")
        XCTAssertEqual(run("return [Storage.length, Storage.prototype.key.length, Storage.prototype.getItem.length, Storage.prototype.setItem.length, Storage.prototype.removeItem.length, Storage.prototype.clear.length].join()"),
                       "OK 0,1,1,2,1,0")
        XCTAssertEqual(run("return Object.prototype.toString.call(localStorage)"), "OK [object Storage]")
        XCTAssertEqual(run("try { new Storage() } catch (e) { return e.name }"), "OK TypeError")
        XCTAssertEqual(run("try { Storage.prototype.getItem.call({}, 'a') } catch (e) { return e.name }"), "OK TypeError")
        XCTAssertEqual(run("try { localStorage.getItem() } catch (e) { return e.name }"), "OK TypeError")
        XCTAssertEqual(run("return Object.getOwnPropertyNames(StorageEvent.prototype).join()"),
                       "OK constructor,key,oldValue,newValue,url,storageArea,initStorageEvent")
        XCTAssertEqual(run("return [StorageEvent.length, StorageEvent.prototype.initStorageEvent.length].join()"), "OK 1,1")
        // Named properties: shadowed names stay the prototype's; set / delete go through setItem / removeItem.
        XCTAssertEqual(run("localStorage.clear(); localStorage.setItem('length','9'); localStorage.setItem('getItem','x'); return [localStorage.length, typeof localStorage.getItem, localStorage.getItem('length')].join()"),
                       "OK 2,function,9")
        XCTAssertEqual(run("localStorage.clear(); localStorage.a = 1; var d = delete localStorage.a; return [d, localStorage.getItem('a')].join()"), "OK true,")
        XCTAssertEqual(run("localStorage.clear(); localStorage.setItem('b','1'); localStorage.setItem('a','1'); localStorage.setItem('c','1'); return Object.keys(localStorage).join()"),
                       "OK c,b,a")
        XCTAssertEqual(run("localStorage.clear(); Storage.prototype.pdata = 'p'; localStorage.pdata = 'v'; var r = [localStorage.pdata, localStorage.getItem('pdata')].join(); delete Storage.prototype.pdata; return r"),
                       "OK p,v")
        XCTAssertEqual(run("localStorage.clear(); return String(localStorage.key(0)) + String(localStorage.getItem('none'))"), "OK nullnull")
    }

    /// WebKit key order (Golden/storage.order.txt), replayed on the pure order model (no engine): WTF's hash table over SuperFastHash /
    /// WYHash (macOS), inserts, deletes, shrink and in-place rehash.
    func testOrderGoldens() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/storage.order.txt")
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("#") }
            .map { $0.split(separator: "\t", maxSplits: 1).map(String.init) }
        func expected(_ needle: String) -> String { rows.first { $0[0] == needle }![1] }
        var o = JustWebStorageOrder(longStringsUseWYHash: true)
        for k in ["b", "a", "c"] { o.insert(k) }
        XCTAssertEqual(o.keys.joined(separator: ","), "c,b,a")
        o = JustWebStorageOrder(keys: ["zeta", "alpha", "m", "0", "10", "2", "1x", "__proto__", "length", "getItem"], longStringsUseWYHash: true)
        XCTAssertEqual(o.keys.joined(separator: ","), "0,length,1x,zeta,10,__proto__,2,getItem,alpha,m")
        o = JustWebStorageOrder(keys: (1...20).map { "k\($0)" }, longStringsUseWYHash: true)
        XCTAssertEqual(o.keys.joined(separator: ","), expected("'k18','k19','k20'].forEach"))
        for k in ["k3", "k5", "k7", "k9", "k11", "k13", "k15", "k17", "k19", "k1", "k2", "k4", "k6"] { o.remove(k) }
        XCTAssertEqual(o.keys.joined(separator: ","), expected("['k3','k5','k7','k9'"))
        for k in ["k3", "zz", "k100", "k7"] { o.insert(k) }
        XCTAssertEqual(o.keys.joined(separator: ","), expected("['k3','zz','k100','k7']"))
        // Long keys (WYHash above 48 code units on macOS), Latin-1, CJK, non-BMP, the empty key.
        let mixed = ["a-very-long-key-name-that-is-longer-than-forty-eight-characters-1",
                     "a-very-long-key-name-that-is-longer-than-forty-eight-characters-2", "b", "\u{e9}t\u{e9}", "\u{4e2d}\u{6587}",
                     "\u{1F600}", String(repeating: "x", count: 100), String(repeating: "y", count: 49), String(repeating: "z", count: 48),
                     String(repeating: "\u{4e2d}", count: 60), ""]
        o = JustWebStorageOrder(keys: mixed, longStringsUseWYHash: true)
        let short = o.keys.map { k -> String in k.utf16.count > 12 ? String(k.prefix(3)) + String(k.utf16.count) : k }
        XCTAssertEqual(short.joined(separator: ","), expected("a-very-long-key-name"))
        o = JustWebStorageOrder(longStringsUseWYHash: true)
        for i in 0..<200 { o.insert("key\(i)") }
        for i in stride(from: 0, to: 200, by: 3) { o.remove("key\(i)") }
        XCTAssertEqual(o.keys.joined(separator: ","), expected("for (var i = 0; i < 200; i++)"))
        // iOS WebKit hashes long strings with SuperFastHash: same order for short keys.
        XCTAssertEqual(JustWebStorageOrder.hash("abc", longStringsUseWYHash: false), JustWebStorageOrder.hash("abc", longStringsUseWYHash: true))
        XCTAssertNotEqual(JustWebStorageOrder.hash(String(repeating: "x", count: 100), longStringsUseWYHash: false),
                          JustWebStorageOrder.hash(String(repeating: "x", count: 100), longStringsUseWYHash: true))
    }

    // MARK: WPT webstorage basics (both areas)

    /// Each case returns "ok" or a description of the failure. `S` = the storage object under test.
    private let wpt: [(String, String)] = [
        ("storage_builtins", """
            S.clear(); var ok = ['key','getItem','setItem','removeItem','clear'].every(function(m){ return typeof S[m] === 'function' });
            return ok && S.length === 0 && S instanceof Storage ? 'ok' : 'builtins'
            """),
        ("storage_length", """
            S.clear(); if (S.length !== 0) return 'len0'; S.setItem('name','x'); S.setItem('age','10');
            if (S.length !== 2) return 'len2'; S.removeItem('name'); return S.length === 1 ? 'ok' : 'len1'
            """),
        ("storage_getitem", """
            S.clear(); S.setItem('name','x'); S.setItem('undefined','foo'); S.setItem('null','bar'); S.setItem('','baz');
            var r = [S.getItem('name'), S.getItem('unknown'), S.getItem(undefined), S.getItem(null), S.getItem(''), S.name, S.unknown, S['']];
            return JSON.stringify(r) === '["x",null,"foo","bar","baz","x",null,"baz"]'.replace(',null,"baz"]', ',null,"baz"]') && S.unknown === undefined ? 'ok' : JSON.stringify(r)
            """),
        ("storage_setitem", """
            S.clear(); S.setItem('name','user1'); if (S.getItem('name') !== 'user1') return 'set';
            S.setItem('name','user2'); if (S.getItem('name') !== 'user2' || S.length !== 1) return 'overwrite';
            S.setItem('k', null); S.setItem('u', undefined); S.setItem('o', {toString: function(){ return 'obj' }});
            S.setItem(1, 2); S.k2 = 3;
            return S.getItem('k') === 'null' && S.getItem('u') === 'undefined' && S.getItem('o') === 'obj' && S.getItem('1') === '2' && S.k2 === '3' ? 'ok' : 'conv'
            """),
        ("storage_removeitem", """
            S.clear(); S.setItem('name','x'); S.removeItem('name'); if (S.getItem('name') !== null) return 'remove';
            S.removeItem('unknown'); S.setItem('a','1'); delete S.a; if (S.getItem('a') !== null) return 'delete';
            S.setItem('b','1'); delete S['b']; S.setItem('null','n'); S.removeItem(null); S.setItem('undefined','u'); S.removeItem(undefined);
            return S.length === 0 ? 'ok' : 'left ' + S.length
            """),
        ("storage_clear", """
            S.clear(); S.setItem('a','1'); S.setItem('b','2'); S.clear(); return S.length === 0 && S.getItem('a') === null && S.a === undefined ? 'ok' : 'clear'
            """),
        ("storage_key", """
            S.clear(); S.setItem('name','x'); S.setItem('age','1'); S.setItem('a','2');
            var keys = [S.key(0), S.key(1), S.key(2)].sort().join();
            if (keys !== 'a,age,name') return 'keys ' + keys;
            if (S.key(3) !== null || S.key(-1) !== null) return 'oob';
            return S.key(0) === S.key(0) && S.key(4294967296) === S.key(0) ? 'ok' : 'stable'
            """),
        ("storage_key_empty_string", """
            S.clear(); S.setItem('', 'empty'); return S.getItem('') === 'empty' && S.key(0) === '' && S[''] === 'empty' ? 'ok' : 'empty'
            """),
        ("missing_arguments", """
            var fails = []; ['key','getItem','removeItem'].forEach(function(m){ try { S[m](); fails.push(m) } catch (e) { if (!(e instanceof TypeError)) fails.push(m) } });
            try { S.setItem('a'); fails.push('setItem') } catch (e) {}
            return fails.length ? fails.join() : 'ok'
            """),
        ("storage_in", """
            S.clear(); if ('name' in S) return 'in0'; S.setItem('name','x'); if (!('name' in S)) return 'in1';
            S.removeItem('name'); return !('name' in S) && ('getItem' in S) ? 'ok' : 'in2'
            """),
        ("storage_enumerate", """
            S.clear(); S.setItem('foo','1'); S.setItem('bar','2'); var seen = [];
            for (var k in S) if (S.hasOwnProperty(k)) seen.push(k);
            if (seen.sort().join() !== 'bar,foo') return 'forin ' + seen;
            if (Object.keys(S).sort().join() !== 'bar,foo') return 'keys';
            return Object.keys(S).join() === [S.key(0), S.key(1)].join() ? 'ok' : 'order'
            """),
        ("storage_set_value_enumerate", """
            S.clear(); S.setItem('a','1'); var d = Object.getOwnPropertyDescriptor(S, 'a');
            return d.value === '1' && d.writable && d.enumerable && d.configurable && !('get' in d) ? 'ok' : JSON.stringify(d)
            """),
        ("storage_supported_property_names", """
            S.clear(); S['a'] = 'x'; S.setItem('b','y'); var n = Object.getOwnPropertyNames(S).sort().join();
            return n === 'a,b' ? 'ok' : n
            """),
        ("storage_string_conversion", """
            S.clear(); S.a = 1; S.b = true; S.c = [1,2]; S[5] = 'five';
            return S.a === '1' && S.b === 'true' && S.c === '1,2' && S.getItem('5') === 'five' && S[5] === 'five' ? 'ok' : 'conv'
            """),
        ("storage_indexing", """
            S.clear(); S.setItem('name','x'); S.name = 'y'; S['name'] = 'z';
            return S.getItem('name') === 'z' && S.length === 1 ? 'ok' : 'idx'
            """),
        ("storage_setitem_quota", """
            S.clear(); var big = 'x'.repeat(5 * 1024 * 1024);
            try { S.setItem('big', big); return 'no throw' } catch (e) {
              if (e.name !== 'QuotaExceededError' || e.code !== 22 || !(e instanceof DOMException)) return e.name + ' ' + e.code;
            }
            return S.getItem('big') === null && S.length === 0 ? 'ok' : 'changed'
            """),
        ("storage_defineProperty_accessor", """
            S.clear(); try { Object.defineProperty(S, 'x', {get: function(){ return 1 }}); return 'no throw' } catch (e) {
              return e instanceof TypeError && S.getItem('x') === null ? 'ok' : String(e) }
            """),
        ("event_constructor", """
            var e = new StorageEvent('storage'); if (!(e instanceof StorageEvent)) return 'inst';
            if (e.key !== null || e.oldValue !== null || e.newValue !== null || e.url !== '' || e.storageArea !== null) return 'defaults';
            try { StorageEvent('storage'); return 'call' } catch (x) {}
            try { new StorageEvent(); return 'noargs' } catch (x) {}
            return 'ok'
            """),
        ("event_constructor_eventinit", """
            var e = new StorageEvent('storage', {key: 'k', oldValue: 'o', newValue: 'n', url: 'u', storageArea: S});
            return e.key === 'k' && e.oldValue === 'o' && e.newValue === 'n' && e.url === 'u' && e.storageArea === S ? 'ok' : 'init'
            """),
        ("event_initstorageevent", """
            var e = new StorageEvent('x'); e.initStorageEvent('storage', false, false, 'k', null, 'n', 'about:blank', S);
            if (e.key !== 'k' || e.oldValue !== null || e.newValue !== 'n' || e.url !== 'about:blank' || e.storageArea !== S) return 'init';
            try { e.initStorageEvent('a', false, false, 'k', null, null, '', {}); return 'storageArea' } catch (x) {}
            return 'ok'
            """),
    ]

    func testWPTWebStorageBasics() {
        for area in ["localStorage", "sessionStorage"] {
            for (name, body) in wpt {
                XCTAssertEqual(run("var S = \(area);\n" + body), "OK ok", "\(area) \(name)")
            }
        }
    }

    // MARK: Areas, origins, hosts (JeffJS StorageBridgeTests)

    func testLocalAndSessionAreSeparate() {
        XCTAssertEqual(run("localStorage.setItem('k','l'); sessionStorage.setItem('k','s'); return localStorage.k + sessionStorage.k"), "OK ls")
        XCTAssertEqual(host.sessionStore.getItem("k", origin: "top https://example.com", area: "session_storage"), "s")
        XCTAssertEqual(host.storeProvider("https://example.com")?.getItem("k", origin: "https://example.com", area: "local_storage"), "l")
    }

    func testOriginIsolationAndSharing() {
        let other = ctx.newRealm()
        other.configureWebStorage(origin: "https://other.example", host: host)
        let same = ctx.newRealm()
        same.configureWebStorage(origin: "https://example.com", host: host)
        XCTAssertEqual(run("localStorage.setItem('shared','1'); return 'x'"), "OK x")
        XCTAssertEqual(run("return String(localStorage.getItem('shared'))", in: other), "OK null")
        XCTAssertEqual(run("return localStorage.getItem('shared')", in: same), "OK 1")
        // Each realm has its own Storage object for the same area.
        XCTAssertEqual(run("return localStorage === localStorage && Object.getPrototypeOf(localStorage) === Storage.prototype", in: same), "OK true")
    }

    func testSessionStorageIsPerBrowsingContext() {
        let tab2 = ctx.newRealm()
        tab2.configureWebStorage(origin: "https://example.com", browsingContext: "tab2", host: host)
        _ = run("sessionStorage.setItem('s','1'); return ''")
        XCTAssertEqual(run("return String(sessionStorage.getItem('s'))", in: tab2), "OK null")
    }

    func testOpaqueOriginThrowsSecurityError() {
        let r = ctx.newRealm()           // not configured; host default origin nil
        XCTAssertEqual(run("return localStorage", in: r), "SecurityError: The operation is insecure.")
        XCTAssertEqual(run("return sessionStorage", in: r), "SecurityError: The operation is insecure.")
        XCTAssertEqual(run("return typeof Object.getOwnPropertyDescriptor(globalThis, 'localStorage').get", in: r), "OK function")
        r.configureWebStorage(origin: "null", host: host)
        XCTAssertEqual(run("return localStorage", in: r), "SecurityError: The operation is insecure.")
    }

    func testPersistentStoreProviderPerOrigin() {
        let a = JustMemoryWebStorage(), b = JustMemoryWebStorage()
        let custom = JustWebStorageHost()
        custom.storeProvider = { $0 == "https://a.example" ? a : ($0 == "https://b.example" ? b : nil) }
        _ = try? a.setItem("pre", forKey: "z", origin: "https://a.example", area: "local_storage")
        _ = try? a.setItem("pre2", forKey: "y", origin: "https://a.example", area: "local_storage")
        let r = ctx.newRealm()
        r.configureWebStorage(url: URL(string: "https://a.example:443/page")!, host: custom)
        XCTAssertEqual(run("localStorage.setItem('x','1'); return [localStorage.z, localStorage.y, localStorage.length].join()", in: r), "OK pre,pre2,3")
        XCTAssertEqual(a.getItem("x", origin: "https://a.example", area: "local_storage"), "1")
        // The order of a store filled behind the engine: WebKit's table built by inserting in store order.
        let order = JustWebStorageOrder(keys: ["z", "y", "x"])
        XCTAssertEqual(run("return Object.keys(localStorage).join()", in: r), "OK " + order.keys.joined(separator: ","))
        // A host change behind the engine's back is picked up (count differs -> replay rebuilt).
        _ = try? a.setItem("w", forKey: "w", origin: "https://a.example", area: "local_storage")
        XCTAssertEqual(run("return localStorage.length + ' ' + Object.keys(localStorage).length + ' ' + localStorage.w", in: r), "OK 4 4 w")
        let none = ctx.newRealm()
        none.configureWebStorage(origin: "https://c.example", host: custom)
        XCTAssertEqual(run("return localStorage", in: none), "SecurityError: The operation is insecure.")
    }

    func testQuotaSharedPerOriginArea() {
        let small = JustWebStorageHost(store: JustMemoryWebStorage(quotaBytes: 16), sessionStore: JustMemoryWebStorage(quotaBytes: 16))
        let r = ctx.newRealm()
        r.configureWebStorage(origin: "https://q.example", host: small)
        XCTAssertEqual(run("localStorage.setItem('abcd','12345678'); return localStorage.length", in: r), "OK 1")
        XCTAssertEqual(run("try { localStorage.setItem('e','12345') } catch (e) { return e.name + ': ' + e.message + ' ' + e.code }", in: r),
                       "OK QuotaExceededError: The quota has been exceeded. 22")
        XCTAssertEqual(run("try { localStorage.e = '12345' } catch (e) { return e.name }", in: r), "OK QuotaExceededError")
        // Replacing with a shorter value always fits.
        XCTAssertEqual(run("localStorage.setItem('abcd','1'); localStorage.setItem('e','12345'); return localStorage.length", in: r), "OK 2")
    }

    // MARK: Storage events

    private func observe(_ host: JustWebStorageHost) -> () -> [String] {
        var log: [String] = []
        host.deliveryObserver = { [unowned self] r, ev in
            let rec = justStorageEventRecord(ev.objPtr)!
            let saved = self.h.pointee.realm
            justEnterRealm(self.h, r)
            let area = justStorageObject(self.h, .local)
            let sess = justStorageObject(self.h, .session)
            let which = rec.storageArea.value.bits == area.bits ? "local" : (rec.storageArea.value.bits == sess.bits ? "session" : "?")
            justFree(self.h, area); justFree(self.h, sess)
            justEnterRealm(self.h, saved)
            log.append("r\(r.pointee.index) \(rec.type) \(which) \(rec.key ?? "null") \(rec.oldValue ?? "null") \(rec.newValue ?? "null") \(rec.url)")
        }
        return { log }
    }

    func testEventsGoToOtherDocumentsOfTheOrigin() {
        let log = observe(host)
        let b = ctx.newRealm(); b.configureWebStorage(origin: "https://example.com", url: "https://example.com/b", host: host)
        let c = ctx.newRealm(); c.configureWebStorage(origin: "https://other.example", host: host)
        let bi = b.realm.pointee.index
        _ = run("localStorage.setItem('k','1'); localStorage.setItem('k','1'); localStorage.setItem('k','2'); localStorage.removeItem('k'); localStorage.removeItem('k'); localStorage.clear(); localStorage.setItem('z','z'); localStorage.clear(); localStorage.clear(); sessionStorage.setItem('s','v'); return ''")
        XCTAssertEqual(log(), [], "events are tasks, not synchronous")
        _ = rt.runLoop()
        XCTAssertEqual(log(), [
            "r\(bi) storage local k null 1 https://example.com/",
            "r\(bi) storage local k 1 2 https://example.com/",
            "r\(bi) storage local k 2 null https://example.com/",
            "r\(bi) storage local z null z https://example.com/",
            "r\(bi) storage local null null null https://example.com/",
            "r\(bi) storage session s null v https://example.com/",
        ])
        _ = c
    }

    func testHostHookAndDeliverStorageEvent() {
        var changes: [JustStorageChange] = []
        host.onChange = { changes.append($0) }
        _ = run("localStorage.setItem('a','1'); sessionStorage.setItem('b','2'); return ''")
        XCTAssertEqual(changes, [
            JustStorageChange(kind: .local, origin: "https://example.com", key: "a", oldValue: nil, newValue: "1", url: "https://example.com/"),
            JustStorageChange(kind: .session, origin: "https://example.com", key: "b", oldValue: nil, newValue: "2", url: "https://example.com/"),
        ])
        // Another runtime delivers it (here: into ctx itself, as a peer document would).
        let ev = ctx.deliverStorageEvent(JustStorageChange(kind: .local, origin: "https://example.com", key: "a", oldValue: nil, newValue: "1", url: "https://peer/"))
        XCTAssertNotNil(ev)
        if let ev {
            ctx.set(ctx.global, "__ev", justDupped(ev))
            XCTAssertEqual(run("return [__ev instanceof StorageEvent, __ev.key, __ev.newValue, __ev.url, __ev.storageArea === localStorage].join()"),
                           "OK true,a,1,https://peer/,true")
            justFree(h, ev)
        }
        XCTAssertNil(ctx.deliverStorageEvent(JustStorageChange(kind: .local, origin: "https://elsewhere", key: nil, oldValue: nil, newValue: nil, url: "")))
    }

    // MARK: Surface

    func testLazyGlobalsAndDescriptors() {
        let g = ctx.newRealm()             // fresh realm: nothing made until touched
        XCTAssertGreaterThan(justLazyEntryCount(g.realm.pointee.global), 0)
        g.configureWebStorage(origin: "https://example.com", host: host)
        XCTAssertEqual(run("var d = Object.getOwnPropertyDescriptor(globalThis, 'localStorage'); return [typeof d.get, d.set, d.enumerable, d.configurable, d.get.name, d.get.length].join()", in: g),
                       "OK function,,true,true,get localStorage,0")
        XCTAssertEqual(run("'use strict'; try { localStorage = 1 } catch (e) { return e.name + ': ' + e.message }", in: g),
                       "OK TypeError: Attempted to assign to readonly property.")
        XCTAssertEqual(run("return Object.getOwnPropertyDescriptor(globalThis, 'sessionStorage').get.call(undefined) === sessionStorage", in: g), "OK true")
        // An eager install (JUST_IDL_EAGER=1 path) gives the same descriptors.
        let e = ctx.newRealm()
        e.configureWebStorage(origin: "https://example.com", host: host)
        let saved = h.pointee.realm
        justEnterRealm(h, e.realm); justStorageInstall(h, eager: true); justEnterRealm(h, saved)
        XCTAssertEqual(run("var d = Object.getOwnPropertyDescriptor(globalThis, 'localStorage'); return [typeof d.get, d.set, d.enumerable, d.configurable, d.get.name].join()", in: e),
                       "OK function,,true,true,get localStorage")
    }

    func testNoStorageWithoutWindowScope() {
        let plain = JustRuntime()
        defer { plain.teardown() }
        let c = plain.newContext()
        let v = c.eval(source: "typeof localStorage + typeof Storage", filename: "t.js")
        XCTAssertEqual(c.string(of: v), "undefinedundefined")
        justFree(plain.heap, v)
    }

    func testNoLeaks() {
        let before = rt.stats.liveObjects
        for _ in 0..<3 {
            _ = run("""
                for (var i = 0; i < 50; i++) { localStorage.setItem('k' + i, 'v'); var e = new StorageEvent('x', {storageArea: localStorage}); e.initStorageEvent('y', 0, 0, 'k', null, null, '', sessionStorage); }
                localStorage.clear(); return Object.keys(localStorage).length
                """)
        }
        _ = rt.collectGarbage()
        XCTAssertLessThanOrEqual(rt.stats.liveObjects, before + 40, "StorageEvent / Storage wrappers released")
    }
}
