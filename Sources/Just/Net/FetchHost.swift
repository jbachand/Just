// Net/FetchHost.swift — BRG-10b: the transport seam under `fetch()` (DOM/Fetch.swift).
//
// The engine runs Fetch's "main fetch" itself on the runtime thread: scheme fetch (about:blank, blob:, data:),
// tainting, CORS preflight + preflight cache, redirects (follow / error / manual), cookies (a `JustCookieJar`),
// Referer / Sec-Fetch-* / Origin, response filtering. Every http(s) HOP (one request, one response, no redirect
// following, no cookie handling of its own when `engineHandlesCookies`) goes through a `JustFetchHost` the app
// implements; the host answers on any thread and the engine posts the answer back to the JS thread as a host task.
//
// `JustURLSessionFetchHost` is the default implementation (just-cli, tests that opt in): URLSession off the JS
// thread, redirects returned to the engine (the 3xx itself), cache mode mapped to URLRequest.CachePolicy as
// JeffJSFetchBridge.applyCachePolicy did. Failures carry JeffJS's wording (JeffJSFetchBridge.performFetch).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One HTTP(S) request the engine asks the host to send. Header values are byte strings (Latin-1).
nonisolated public struct JustFetchHTTPRequest: Sendable {
    /// Unique per process; `cancelFetch(id:)` names it.
    public var id: Int
    public var url: String
    public var method: String
    /// The complete header list, in order (User-Agent / Accept-Language may be added by the host when absent).
    public var headers: [(name: String, value: String)]
    public var body: [UInt8]?
    /// Fetch request mode: "cors", "no-cors", "same-origin", "navigate".
    public var mode: String
    /// "omit", "same-origin", "include".
    public var credentials: String
    /// Fetch cache mode: "default", "no-store", "reload", "no-cache", "force-cache", "only-if-cached".
    public var cache: String
    public var keepalive: Bool
    /// A CORS preflight (OPTIONS): never carries credentials.
    public var isPreflight: Bool
    /// Fetch destination ("" = empty; "beacon" for sendBeacon is reported as "").
    public var destination: String
    /// True when the engine owns cookies (a `JustCookieJar` is configured): the `Cookie` header is already in
    /// `headers` (or deliberately absent) and the host must neither add stored cookies nor store `Set-Cookie`.
    public var engineHandlesCookies: Bool

    public init(id: Int, url: String, method: String, headers: [(name: String, value: String)], body: [UInt8]?,
                mode: String, credentials: String, cache: String, keepalive: Bool, isPreflight: Bool,
                destination: String, engineHandlesCookies: Bool) {
        self.id = id; self.url = url; self.method = method; self.headers = headers; self.body = body
        self.mode = mode; self.credentials = credentials; self.cache = cache; self.keepalive = keepalive
        self.isPreflight = isPreflight; self.destination = destination; self.engineHandlesCookies = engineHandlesCookies
    }
}

/// The answer to one hop: a redirect status comes back as is (the engine follows it).
nonisolated public struct JustFetchHTTPResponse: Sendable {
    public var status: Int
    public var statusText: String
    /// The URL that answered (normally the request URL).
    public var url: String
    /// Every header line, in order; each `Set-Cookie` is its own entry.
    public var headers: [(name: String, value: String)]
    public var body: [UInt8]
    public init(status: Int, statusText: String = "", url: String, headers: [(name: String, value: String)] = [], body: [UInt8] = []) {
        self.status = status; self.statusText = statusText; self.url = url; self.headers = headers; self.body = body
    }
}

/// The app's network transport for `fetch()` / `navigator.sendBeacon`. `startFetch` and `cancelFetch` are called on
/// the runtime (JS) thread; `completion` may be called on any thread, exactly once (not after `cancelFetch`, though
/// a late call is ignored). A failure's message becomes the TypeError's message.
nonisolated public protocol JustFetchHost: AnyObject {
    func startFetch(_ request: JustFetchHTTPRequest,
                    completion: @escaping @Sendable (Result<JustFetchHTTPResponse, JustFetchFailure>) -> Void)
    func cancelFetch(id: Int)
}

nonisolated public extension JustFetchHost {
    func cancelFetch(id: Int) {}
}

/// Reason phrases for the common statuses (URLSession does not expose the server's).
nonisolated func justHTTPReasonPhrase(_ status: Int) -> String {
    switch status {
    case 100: return "Continue"
    case 101: return "Switching Protocols"
    case 200: return "OK"
    case 201: return "Created"
    case 202: return "Accepted"
    case 203: return "Non-Authoritative Information"
    case 204: return "No Content"
    case 205: return "Reset Content"
    case 206: return "Partial Content"
    case 300: return "Multiple Choices"
    case 301: return "Moved Permanently"
    case 302: return "Found"
    case 303: return "See Other"
    case 304: return "Not Modified"
    case 307: return "Temporary Redirect"
    case 308: return "Permanent Redirect"
    case 400: return "Bad Request"
    case 401: return "Unauthorized"
    case 403: return "Forbidden"
    case 404: return "Not Found"
    case 405: return "Method Not Allowed"
    case 406: return "Not Acceptable"
    case 408: return "Request Timeout"
    case 409: return "Conflict"
    case 410: return "Gone"
    case 412: return "Precondition Failed"
    case 413: return "Payload Too Large"
    case 415: return "Unsupported Media Type"
    case 416: return "Range Not Satisfiable"
    case 418: return "I'm a teapot"
    case 422: return "Unprocessable Content"
    case 429: return "Too Many Requests"
    case 500: return "Internal Server Error"
    case 501: return "Not Implemented"
    case 502: return "Bad Gateway"
    case 503: return "Service Unavailable"
    case 504: return "Gateway Timeout"
    default: return ""
    }
}

// MARK: - Default host (URLSession)

/// URLSession transport: runs off the JS thread, hands every 3xx back to the engine, keeps no cookies of its own
/// when the engine has a jar (otherwise URLSession's shared storage, per `credentials`, as JeffJS's legacy path).
nonisolated public final class JustURLSessionFetchHost: NSObject, JustFetchHost, URLSessionTaskDelegate, @unchecked Sendable {
    private var session: URLSession!
    private let lock = NSLock()
    private var tasks: [Int: URLSessionTask] = [:]

    public init(configuration: URLSessionConfiguration = .default) {
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// Cancels everything and breaks the session's strong reference to this host.
    public func invalidate() { session.invalidateAndCancel() }

    public func startFetch(_ request: JustFetchHTTPRequest,
                           completion: @escaping @Sendable (Result<JustFetchHTTPResponse, JustFetchFailure>) -> Void) {
        guard let url = URL(string: request.url) else {
            completion(.failure(JustFetchFailure(message: "Failed to parse URL: \(request.url)")))
            return
        }
        var r = URLRequest(url: url)
        r.httpMethod = request.method
        for (n, v) in request.headers {
            if r.value(forHTTPHeaderField: n) == nil { r.setValue(v, forHTTPHeaderField: n) } else { r.addValue(v, forHTTPHeaderField: n) }
        }
        if let b = request.body { r.httpBody = Data(b) }
        if request.engineHandlesCookies || request.isPreflight {
            r.httpShouldHandleCookies = false
        } else {
            r.httpShouldHandleCookies = request.credentials != "omit"
        }
        switch request.cache {   // JeffJSFetchBridge.applyCachePolicy
        case "no-store", "reload": r.cachePolicy = .reloadIgnoringLocalCacheData
        case "no-cache":           r.cachePolicy = .reloadRevalidatingCacheData
        case "force-cache":        r.cachePolicy = .returnCacheDataElseLoad
        case "only-if-cached":     r.cachePolicy = .returnCacheDataDontLoad
        default: break
        }
        if request.isPreflight { r.cachePolicy = .reloadIgnoringLocalCacheData }
        let id = request.id
        let task = session.dataTask(with: r) { [weak self] data, response, error in
            self?.lock.lock(); self?.tasks.removeValue(forKey: id); self?.lock.unlock()
            if let error {
                if (error as? URLError)?.code == .cancelled { return }   // cancelFetch: the engine already settled
                completion(.failure(JustFetchFailure(message: error.localizedDescription)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(JustFetchFailure(message: "Failed to fetch")))
                return
            }
            var headers: [(name: String, value: String)] = []
            for (k, v) in http.allHeaderFields {
                let name = String(describing: k)
                if name.lowercased() == "set-cookie" { continue }
                headers.append((name, String(describing: v)))
            }
            headers.sort { $0.name.lowercased() < $1.name.lowercased() }
            for line in JustCookieParsing.setCookieLines(from: http) { headers.append(("Set-Cookie", line)) }
            completion(.success(JustFetchHTTPResponse(status: http.statusCode, statusText: justHTTPReasonPhrase(http.statusCode),
                                                      url: http.url?.absoluteString ?? request.url,
                                                      headers: headers, body: data.map { Array($0) } ?? [])))
        }
        lock.lock(); tasks[id] = task; lock.unlock()
        task.resume()
    }

    public func cancelFetch(id: Int) {
        lock.lock(); let t = tasks.removeValue(forKey: id); lock.unlock()
        t?.cancel()
    }

    /// The engine follows redirects itself: URLSession returns the 3xx response.
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
