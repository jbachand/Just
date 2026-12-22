// WebSDKNetwork.swift — every byte a hosted script sends goes through here.
//
// The engine runs Fetch itself (CORS, redirects, cookies, Referer) and hands each HTTP hop to a `JustFetchHost`.
// `PageNetwork` is that host for one page: it reports the request, asks the app's `requestHandler` what to do
// (send, rewrite, block, answer locally), sends through URLSession and reports the answer. Script and image loads,
// which the engine leaves to its embedder, take the same path, so the app sees one stream of requests whatever API
// the script used. WebSocket and EventSource connections are reported when they open.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
import Just

/// Request ids for events: one counter per process, so ids are unique across hosts.
nonisolated final class WebSDKRequestIDs: @unchecked Sendable {
    static let shared = WebSDKRequestIDs()
    private let lock = NSLock()
    private var next = 0
    private var ownNext = -1
    /// The id events carry.
    func event() -> Int { lock.lock(); defer { lock.unlock() }; next += 1; return next }
    /// A transport id for a request this package makes itself (negative: the engine's own ids are positive).
    func transport() -> Int { lock.lock(); defer { lock.unlock() }; ownNext -= 1; return ownNext }
}

nonisolated final class PageNetwork: JustFetchHost, @unchecked Sendable {
    let transport: JustURLSessionFetchHost
    let userAgent: String
    let cookieJar: JustCookieJar
    let pageURL: String
    /// Reports an event (any thread).
    var emit: (@Sendable (WebSDKEvent) -> Void)?
    /// The app's decision (any thread). nil = proceed.
    var decide: (@Sendable (WebSDKRequest) -> WebSDKRequestDecision)?
    private let lock = NSLock()
    private var active = 0
    /// Requests sent and not yet answered.
    var inFlight: Int { lock.lock(); defer { lock.unlock() }; return active }
    private func count(_ delta: Int) { lock.lock(); active += delta; lock.unlock() }

    init(userAgent: String, cookieJar: JustCookieJar, pageURL: String) {
        self.userAgent = userAgent
        self.cookieJar = cookieJar
        self.pageURL = pageURL
        // Nothing of the app's own URLSession state (cookies, cache, credentials) leaks into a hosted script's
        // requests: the page has its own cookie jar and the engine applies it.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        transport = JustURLSessionFetchHost(configuration: configuration)
    }

    func invalidate() {
        emit = nil
        decide = nil
        transport.invalidate()
    }

    // MARK: JustFetchHost (fetch, XMLHttpRequest, sendBeacon)

    func startFetch(_ request: JustFetchHTTPRequest,
                    completion: @escaping @Sendable (Result<JustFetchHTTPResponse, JustFetchFailure>) -> Void) {
        send(request, kind: .http, completion: completion)
    }

    func cancelFetch(id: Int) { transport.cancelFetch(id: id) }

    /// One hop: report, decide, send, report the answer.
    private func send(_ engineRequest: JustFetchHTTPRequest, kind: WebSDKRequestKind,
                      completion finished: @escaping @Sendable (Result<JustFetchHTTPResponse, JustFetchFailure>) -> Void) {
        count(1)
        let completion: @Sendable (Result<JustFetchHTTPResponse, JustFetchFailure>) -> Void = { [weak self] result in
            finished(result)
            self?.count(-1)
        }
        var hop = engineRequest
        if !hop.headers.contains(where: { $0.name.lowercased() == "user-agent" }) {
            hop.headers.append(("User-Agent", userAgent))
        }
        let eventID = WebSDKRequestIDs.shared.event()
        var described = WebSDKRequest(id: eventID, kind: kind, url: hop.url, method: hop.method, headers: hop.headers,
                                      body: hop.body.map { Data($0) }, isPreflight: hop.isPreflight)
        let decision = decide?(described) ?? .proceed
        if case .rewrite(let changed) = decision {
            described = changed
            described.id = eventID
            described.kind = kind
            hop.url = changed.url
            hop.method = changed.method
            hop.headers = changed.headers
            hop.body = changed.body.map { Array($0) }
        }
        let emit = self.emit
        emit?(.request(described))
        switch decision {
        case .block:
            emit?(.requestFailed(requestID: eventID, url: described.url, reason: "blocked by the app"))
            DispatchQueue.global().async {
                completion(.failure(JustFetchFailure(message: "Load failed")))
            }
        case .respond(var answer):
            answer.requestID = eventID
            if answer.url.isEmpty { answer.url = described.url }
            emit?(.response(answer))
            let response = JustFetchHTTPResponse(status: answer.status, statusText: PageNetwork.reason(answer.status),
                                                 url: answer.url, headers: answer.headers, body: Array(answer.body))
            DispatchQueue.global().async { completion(.success(response)) }
        case .proceed, .rewrite:
            let url = described.url
            transport.startFetch(hop) { result in
                switch result {
                case .success(let r):
                    emit?(.response(WebSDKResponse(requestID: eventID, url: r.url, status: r.status, headers: r.headers,
                                                   body: Data(r.body))))
                case .failure(let f):
                    emit?(.requestFailed(requestID: eventID, url: url, reason: f.message))
                }
                completion(result)
            }
        }
    }

    private static func reason(_ status: Int) -> String {
        HTTPURLResponse.localizedString(forStatusCode: status).capitalized
    }

    // MARK: Subresources the engine leaves to the embedder (scripts, images)

    /// A GET for a script or an image, following redirects, with the page's cookies. `completion` on any thread.
    func loadSubresource(_ url: String, kind: WebSDKRequestKind, accept: String, redirectsLeft: Int = 20,
                         completion: @escaping @Sendable (Result<JustFetchHTTPResponse, JustFetchFailure>) -> Void) {
        var headers: [(name: String, value: String)] = [("Accept", accept)]
        if let page = URL(string: pageURL), let scheme = page.scheme, let host = page.host {
            let port = page.port.map { ":\($0)" } ?? ""
            headers.append(("Referer", "\(scheme)://\(host)\(port)/"))
        }
        let target = URL(string: url)
        if let target, let cookie = cookieJar.cookieHeader(for: target, sameSite: sameSite(target)) {
            headers.append(("Cookie", cookie))
        }
        let request = JustFetchHTTPRequest(id: WebSDKRequestIDs.shared.transport(), url: url, method: "GET",
                                           headers: headers, body: nil, mode: "no-cors", credentials: "include",
                                           cache: "default", keepalive: false, isPreflight: false,
                                           destination: kind.rawValue, engineHandlesCookies: true)
        send(request, kind: kind) { [self] result in
            guard case .success(let response) = result else { completion(result); return }
            if let target {
                let lines = response.headers.filter { $0.name.lowercased() == "set-cookie" }.map { $0.value }
                if !lines.isEmpty { cookieJar.store(setCookieLines: lines, for: target) }
            }
            if (301...308).contains(response.status), response.status != 304, response.status != 305, response.status != 306,
               let location = response.headers.first(where: { $0.name.lowercased() == "location" })?.value,
               let next = URL(string: location, relativeTo: target)?.absoluteString {
                guard redirectsLeft > 0 else {
                    completion(.failure(JustFetchFailure(message: "too many redirects")))
                    return
                }
                loadSubresource(next, kind: kind, accept: accept, redirectsLeft: redirectsLeft - 1, completion: completion)
                return
            }
            completion(.success(response))
        }
    }

    private func sameSite(_ target: URL) -> Bool {
        guard let page = URL(string: pageURL) else { return false }
        return JustCookieParsing.site(of: page) == JustCookieParsing.site(of: target)
    }

    /// The text of a script response (UTF-8 unless the response names another charset; BOM dropped).
    static func scriptText(_ response: JustFetchHTTPResponse) -> String {
        var bytes = response.body
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        let contentType = response.headers.first { $0.name.lowercased() == "content-type" }?.value.lowercased() ?? ""
        if contentType.contains("charset=iso-8859-1") || contentType.contains("charset=latin1")
            || contentType.contains("charset=windows-1252") {
            return String(decoding: bytes.map { UInt16($0) }, as: UTF16.self)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Subresource Integrity (W3C SRI): true when `integrity` is empty, names no algorithm this runtime knows, or
    /// one of the hashes of its strongest algorithm matches `body`.
    static func integrityMatches(_ integrity: String, body: [UInt8]) -> Bool {
        var best = 0
        var hashes: [String] = []
        for item in integrity.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }) {
            let token = item.split(separator: "?")[0]
            guard let dash = token.firstIndex(of: "-") else { continue }
            let strength: Int
            switch token[..<dash].lowercased() {
            case "sha256": strength = 256
            case "sha384": strength = 384
            case "sha512": strength = 512
            default: continue
            }
            if strength > best { best = strength; hashes = [] }
            if strength == best { hashes.append(String(token[token.index(after: dash)...])) }
        }
        guard best > 0 else { return true }
        let data = Data(body)
        let digest: Data
        #if canImport(CryptoKit)
        switch best {
        case 256: digest = Data(SHA256.hash(data: data))
        case 384: digest = Data(SHA384.hash(data: data))
        default: digest = Data(SHA512.hash(data: data))
        }
        #else
        switch best {
        case 256: digest = Data(PortableSHA.sha256(Array(body)))
        case 384: digest = Data(PortableSHA.sha384(Array(body)))
        default: digest = Data(PortableSHA.sha512(Array(body)))
        }
        #endif
        return hashes.contains(digest.base64EncodedString())
    }

    /// Pixel size from a GIF / PNG / JPEG header (0 x 0 when the bytes are something else).
    static func imageSize(_ b: [UInt8]) -> (width: UInt32, height: UInt32) {
        if b.count >= 10, b[0] == 0x47, b[1] == 0x49, b[2] == 0x46 {   // GIF
            return (UInt32(b[6]) | UInt32(b[7]) << 8, UInt32(b[8]) | UInt32(b[9]) << 8)
        }
        if b.count >= 24, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 {   // PNG IHDR
            let w = UInt32(b[16]) << 24 | UInt32(b[17]) << 16 | UInt32(b[18]) << 8 | UInt32(b[19])
            let h = UInt32(b[20]) << 24 | UInt32(b[21]) << 16 | UInt32(b[22]) << 8 | UInt32(b[23])
            return (w, h)
        }
        if b.count >= 4, b[0] == 0xFF, b[1] == 0xD8 {   // JPEG: walk the segments to a start-of-frame
            var i = 2
            while i + 9 < b.count, b[i] == 0xFF {
                let marker = b[i + 1]
                let length = Int(b[i + 2]) << 8 | Int(b[i + 3])
                if (0xC0...0xCF).contains(marker), marker != 0xC4, marker != 0xC8, marker != 0xCC {
                    return (UInt32(b[i + 7]) << 8 | UInt32(b[i + 8]), UInt32(b[i + 5]) << 8 | UInt32(b[i + 6]))
                }
                i += 2 + max(length, 2)
            }
        }
        return (0, 0)
    }
}

// MARK: - Sockets

/// Reports `new WebSocket(url)` and the frames the script sends, then lets the URLSession host do the work.
nonisolated final class PageWebSocketHost: JustWebSocketHost {
    let inner: JustURLSessionWebSocketHost
    let network: PageNetwork

    init(network: PageNetwork) {
        self.network = network
        inner = JustURLSessionWebSocketHost(pageCookieJar: network.cookieJar, userAgent: network.userAgent, wake: {})
    }

    func connect(_ request: JustWebSocketRequest, client: JustWebSocketClient) -> JustWebSocketConnection {
        let id = WebSDKRequestIDs.shared.event()
        var headers: [(name: String, value: String)] = []
        if let origin = request.origin { headers.append(("Origin", origin)) }
        if !request.protocols.isEmpty { headers.append(("Sec-WebSocket-Protocol", request.protocols.joined(separator: ", "))) }
        let described = WebSDKRequest(id: id, kind: .webSocket, url: request.url, method: "GET", headers: headers)
        let decision = network.decide?(described) ?? .proceed
        network.emit?(.request(described))
        switch decision {
        case .block, .respond:
            network.emit?(.requestFailed(requestID: id, url: request.url, reason: "blocked by the app"))
            client.didFail("blocked by the app")
            return ReportingConnection(inner: nil, id: id, emit: network.emit)
        case .proceed, .rewrite:
            return ReportingConnection(inner: inner.connect(request, client: client), id: id, emit: network.emit)
        }
    }

    private final class ReportingConnection: JustWebSocketConnection {
        let inner: JustWebSocketConnection?
        let id: Int
        let emit: (@Sendable (WebSDKEvent) -> Void)?
        init(inner: JustWebSocketConnection?, id: Int, emit: (@Sendable (WebSDKEvent) -> Void)?) {
            self.inner = inner; self.id = id; self.emit = emit
        }
        func send(text: String) {
            emit?(.webSocketSent(requestID: id, text: text, data: nil))
            inner?.send(text: text)
        }
        func send(data: Data) {
            emit?(.webSocketSent(requestID: id, text: nil, data: data))
            inner?.send(data: data)
        }
        func close(code: Int?, reason: String) { inner?.close(code: code, reason: reason) }
        func cancel() { inner?.cancel() }
    }
}

/// Reports `new EventSource(url)`, then lets the URLSession host do the work.
nonisolated final class PageEventSourceHost: JustEventSourceHost {
    let inner = JustURLSessionEventSourceHost()
    let network: PageNetwork

    init(network: PageNetwork) {
        self.network = network
        inner.userAgent = network.userAgent
    }

    func open(_ request: JustEventSourceRequest, client: JustEventSourceClient) -> JustEventSourceConnection {
        let id = WebSDKRequestIDs.shared.event()
        let described = WebSDKRequest(id: id, kind: .eventSource, url: request.url, method: "GET",
                                      headers: request.headers.map { (name: $0.0, value: $0.1) })
        let decision = network.decide?(described) ?? .proceed
        network.emit?(.request(described))
        switch decision {
        case .block, .respond:
            network.emit?(.requestFailed(requestID: id, url: request.url, reason: "blocked by the app"))
            client.didFail()
            return Cancelled()
        case .proceed, .rewrite:
            return inner.open(request, client: client)
        }
    }

    private final class Cancelled: JustEventSourceConnection { func cancel() {} }
}

// MARK: - Storage on disk

/// localStorage that survives relaunches: one JSON file per origin and area under `directory`, loaded on first use,
/// written back off the JS thread after each change. Thread-safe; one instance serves every page of a host.
nonisolated final class WebSDKFileStorage: JustWebStorageStore, @unchecked Sendable {
    private let directory: URL
    private let memory = JustMemoryWebStorage()
    private let lock = NSLock()
    private var loaded: Set<String> = []
    private let writer = DispatchQueue(label: "just.sdk.storage")

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    static func fileName(_ origin: String, _ area: String) -> String {
        let safe = (origin + "." + area).map { c -> Character in
            c.isLetter || c.isNumber || c == "." || c == "-" || c == "_" ? c : "_"
        }
        return String(safe) + ".json"
    }

    private func file(_ origin: String, _ area: String) -> URL {
        directory.appendingPathComponent(WebSDKFileStorage.fileName(origin, area))
    }

    private func ensureLoaded(_ origin: String, _ area: String) {
        let key = origin + "\u{0}" + area
        lock.lock()
        let first = loaded.insert(key).inserted
        lock.unlock()
        guard first, let data = try? Data(contentsOf: file(origin, area)),
              let pairs = try? JSONDecoder().decode([[String]].self, from: data) else { return }
        for pair in pairs where pair.count == 2 {
            _ = try? memory.setItem(pair[1], forKey: pair[0], origin: origin, area: area)
        }
    }

    private func save(_ origin: String, _ area: String) {
        let pairs = memory.keys(origin: origin, area: area).map { [$0, memory.getItem($0, origin: origin, area: area) ?? ""] }
        let url = file(origin, area)
        writer.async {
            if let data = try? JSONEncoder().encode(pairs) { try? data.write(to: url, options: .atomic) }
        }
    }

    /// Blocks until pending writes are on disk.
    func flush() { writer.sync {} }

    func getItem(_ key: String, origin: String, area: String) -> String? {
        ensureLoaded(origin, area)
        return memory.getItem(key, origin: origin, area: area)
    }
    func setItem(_ value: String, forKey key: String, origin: String, area: String) throws -> String? {
        ensureLoaded(origin, area)
        let old = try memory.setItem(value, forKey: key, origin: origin, area: area)
        save(origin, area)
        return old
    }
    func removeItem(_ key: String, origin: String, area: String) -> String? {
        ensureLoaded(origin, area)
        let old = memory.removeItem(key, origin: origin, area: area)
        if old != nil { save(origin, area) }
        return old
    }
    func clear(origin: String, area: String) -> Bool {
        ensureLoaded(origin, area)
        let changed = memory.clear(origin: origin, area: area)
        if changed { save(origin, area) }
        return changed
    }
    func keys(origin: String, area: String) -> [String] {
        ensureLoaded(origin, area)
        return memory.keys(origin: origin, area: area)
    }
}
