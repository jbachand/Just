import Foundation
import XCTest
@testable import Just

final class IndexedDBTests: XCTestCase {
    private func withPage(origin: String? = "https://shop.test", host: JustIndexedDBHost = .init(),
                          features: JustWebFeatures = .all, _ body: (JustContext) throws -> Void) rethrows {
        var options = JustOptions()
        options.globalScope = .window
        options.features = features
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let page = runtime.newContext()
        page.configureWebStorage(origin: origin)
        page.indexedDBHost = host
        try body(page)
    }

    @discardableResult
    private func evaluate(_ page: JustContext, _ js: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        let result = page.eval(source: js, filename: "indexeddb-test.js")
        if result.isException {
            let error = page.takeException()
            defer { page.release(error) }
            XCTFail(page.errorText(error) ?? "JS exception", file: file, line: line)
            return ""
        }
        defer { page.release(result) }
        return page.string(of: result) ?? ""
    }

    private func drain(_ page: JustContext, file: StaticString = #filePath, line: UInt = #line) {
        page.drainMicrotasks()
        for _ in 0..<200 { if !page.owner.tick() { return } }
        XCTFail("IndexedDB tasks did not settle", file: file, line: line)
    }

    func testUpgradeCommitIndexCursorAndPersistenceAcrossPages() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        func makeHost() -> JustIndexedDBHost { JustIndexedDBHost(backend: JustFileIndexedDB(directory: directory)) }

        withPage(host: makeHost()) { page in
            evaluate(page, """
                var log = [], open = indexedDB.open('catalog', 1);
                open.onupgradeneeded = function(e) {
                    log.push(e.oldVersion + '>' + e.newVersion);
                    var db = open.result;
                    var store = db.createObjectStore('items', { keyPath: 'id', autoIncrement: true });
                    store.createIndex('byName', 'name', {unique:true});
                    store.add({name:'banana'}); store.add({name:'apple'});
                };
                open.onsuccess = function() { log.push(open.result.version); open.result.close() };
                """)
            drain(page)
            XCTAssertEqual(evaluate(page, "log.join('|')"), "0>1|1")
        }
        withPage(host: makeHost()) { page in
            evaluate(page, """
                var log = [], open = indexedDB.open('catalog');
                open.onupgradeneeded = function(){ log.push('unexpected upgrade') };
                open.onsuccess = function(){
                    var db = open.result;
                    var tx = db.transaction('items');
                    var c = tx.objectStore('items').index('byName').openCursor();
                    c.onsuccess = function(){ var v = c.result; if(v){ log.push(v.key + ':' + v.value.id); v.continue() } };
                    tx.oncomplete = function(){ db.close(); indexedDB.deleteDatabase('catalog').onsuccess = function(){ log.push('deleted') } };
                };
                """)
            drain(page)
            XCTAssertEqual(evaluate(page, "log.join('|')"), "apple:2|banana:1|deleted")
        }
        withPage(host: makeHost()) { page in
            evaluate(page, "var names; indexedDB.databases().then(x=>names=x.map(d=>d.name).join(','))")
            drain(page)
            XCTAssertEqual(evaluate(page, "names"), "")
        }
    }

    func testRequestErrorBubblesAndUncanceledErrorRollsBack() {
        withPage { page in
            evaluate(page, """
                var log = [], open = indexedDB.open('tx');
                open.onupgradeneeded = () => open.result.createObjectStore('s');
                open.onsuccess = function() {
                    var db = open.result, tx = db.transaction('s','readwrite'), store = tx.objectStore('s');
                    store.add('first',1);
                    var dupe = store.add('second',1);
                    dupe.onerror = e => log.push(e.target.error.name);
                    tx.onerror = e => log.push(e.target === dupe);
                    db.onerror = e => log.push(e.target === dupe);
                    tx.onabort = function(){
                        var q = db.transaction('s').objectStore('s').count();
                        q.onsuccess = function(){ log.push(q.result); db.close() };
                    };
                };
                """)
            drain(page)
            XCTAssertEqual(evaluate(page, "log.join('|')"), "ConstraintError|true|true|0")
        }
    }

    func testFailedInsertPreservesGeneratorAndMaximumKeyExhaustsIt() {
        withPage { page in
            evaluate(page, """
                var log = [], open = indexedDB.open('keys');
                open.onupgradeneeded = function(){
                    var s = open.result.createObjectStore('s',{autoIncrement:true});
                    s.createIndex('u','u',{unique:true});
                    s.add({u:'a'});
                    s.add({u:'a'}).onerror = e => { e.preventDefault(); log.push(e.target.error.name) };
                    s.add({u:'b'}).onsuccess = e => log.push(e.target.result);
                    s.add({u:'c'},9007199254740991);
                    s.add({u:'d'}).onsuccess = e => log.push(e.target.result);
                    s.add({u:'e'}).onerror = e => { e.preventDefault(); log.push(e.target.error.name) };
                };
                """)
            drain(page)
            XCTAssertEqual(evaluate(page, "log.join('|')"), "ConstraintError|2|9007199254740992|ConstraintError")
        }
    }

    func testProfileAndOpaqueOrigin() {
        withPage(features: .core) { page in
            XCTAssertEqual(evaluate(page, "('indexedDB' in globalThis) + ',' + typeof IDBFactory"), "false,undefined")
        }
        withPage(origin: nil) { page in
            evaluate(page, """
                var denied; try { indexedDB.open('x') } catch(e) { denied = e.name }
                indexedDB.databases().catch(e => denied += ',' + e.name)
                """)
            drain(page)
            XCTAssertEqual(evaluate(page, "denied"), "SecurityError,SecurityError")
        }
    }

    func testClearWebsiteDataRejectsAStaleCommit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = JustFileIndexedDB(directory: directory)
        let other = JustFileIndexedDB(directory: directory)
        let old = try first.commit(origin: "a", name: "db", expectedRevision: nil, changes: [.setVersion(1)])
        _ = try other.commit(origin: "b", name: "db", expectedRevision: nil, changes: [.setVersion(1)])
        let unrelated = directory.appendingPathComponent("preferences.plist")
        try Data("keep".utf8).write(to: unrelated)
        try first.removeAllDatabases()
        try first.removeAllDatabases()
        XCTAssertEqual(try Data(contentsOf: unrelated), Data("keep".utf8))
        XCTAssertEqual(try other.databaseNames(origin: "a"), [])
        XCTAssertEqual(try other.databaseNames(origin: "b"), [])
        XCTAssertThrowsError(try other.commit(origin: "a", name: "db", expectedRevision: old, changes: [.setVersion(2)]))
    }

    func testBackendSeparatesOriginsAndRejectsStaleWrites() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        for backend: JustIndexedDBBackend in [JustMemoryIndexedDB(), JustFileIndexedDB(directory: directory)] {
            let revision = try backend.commit(origin: "A", name: "../catalog", expectedRevision: nil, changes: [.setVersion(1)])
            XCTAssertEqual(try backend.databaseNames(origin: "A"), ["../catalog"])
            XCTAssertEqual(try backend.databaseNames(origin: "B"), [])
            XCTAssertThrowsError(try backend.commit(origin: "A", name: "../catalog", expectedRevision: nil, changes: [.setVersion(2)]))
            XCTAssertThrowsError(try backend.delete(origin: "A", name: "../catalog", expectedRevision: UUID()))
            XCTAssertEqual(try backend.load(origin: "A", name: "../catalog")?.revision, revision)
            try backend.delete(origin: "A", name: "../catalog", expectedRevision: revision)
        }
    }
}
