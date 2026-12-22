// WebSDKEvent.swift — everything a hosted script does that the app can observe.
//
// A web SDK in a browser produces side effects: network requests, console output, storage and cookie writes, DOM
// insertions, navigation attempts, dialogs, uncaught errors, messages to its embedder. Each of them reaches the app
// as one `WebSDKEvent`, so the app can log it, forward it, answer it or block it.

import Foundation

// MARK: - Network

/// What made a request.
nonisolated public enum WebSDKRequestKind: String, Sendable {
    /// `fetch()`, `XMLHttpRequest`, `navigator.sendBeacon`.
    case http
    /// A `<script src>` the page inserted (an SDK loading its own chunks), or a script the app asked to load.
    case script
    /// An image request: `new Image().src = …` (tracking pixels) or an `<img>` put in the document.
    case image
    /// `new WebSocket(url)`.
    case webSocket
    /// `new EventSource(url)`.
    case eventSource
}

/// One outgoing request, before it is sent.
nonisolated public struct WebSDKRequest: Sendable {
    /// Unique per host; the matching `.response` / `.requestFailed` carries the same id.
    public var id: Int
    public var kind: WebSDKRequestKind
    public var url: String
    public var method: String
    public var headers: [(name: String, value: String)]
    public var body: Data?
    /// A CORS preflight the engine sends before the real request.
    public var isPreflight: Bool

    public init(id: Int, kind: WebSDKRequestKind, url: String, method: String = "GET",
                headers: [(name: String, value: String)] = [], body: Data? = nil, isPreflight: Bool = false) {
        self.id = id; self.kind = kind; self.url = url; self.method = method
        self.headers = headers; self.body = body; self.isPreflight = isPreflight
    }

    /// The first header named `name` (case-insensitive).
    public func header(_ name: String) -> String? {
        let n = name.lowercased()
        return headers.first { $0.name.lowercased() == n }?.value
    }
    /// The body as UTF-8 text, when it is text.
    public var bodyText: String? { body.flatMap { String(data: $0, encoding: .utf8) } }
    /// The body parsed as JSON, when it is JSON.
    public var bodyJSON: WebSDKValue? { bodyText.flatMap { WebSDKValue(json: $0) } }
    /// The query items of the URL, in order.
    public var queryItems: [(name: String, value: String)] {
        (URLComponents(string: url)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
    }
}

/// The answer to a request (from the network, or the one the app supplied).
nonisolated public struct WebSDKResponse: Sendable {
    public var requestID: Int
    public var url: String
    public var status: Int
    public var headers: [(name: String, value: String)]
    public var body: Data

    public init(requestID: Int = 0, url: String = "", status: Int = 200,
                headers: [(name: String, value: String)] = [], body: Data = Data()) {
        self.requestID = requestID; self.url = url; self.status = status; self.headers = headers; self.body = body
    }

    /// A response for `WebSDKRequestDecision.respond` with a JSON body.
    public static func json(_ value: WebSDKValue, status: Int = 200) -> WebSDKResponse {
        WebSDKResponse(status: status, headers: [("Content-Type", "application/json")], body: Data(value.json.utf8))
    }
    /// An empty success answer (what most collection endpoints return).
    public static var noContent: WebSDKResponse { WebSDKResponse(status: 204) }
}

/// What the app decides about a request (`WebSDK.requestHandler`).
nonisolated public enum WebSDKRequestDecision: Sendable {
    /// Send it as it is.
    case proceed
    /// Send this request instead (URL, method, headers and body may be changed).
    case rewrite(WebSDKRequest)
    /// Do not send it; the script sees a network error.
    case block
    /// Do not send it; the script receives this response (the request never leaves the device).
    case respond(WebSDKResponse)
}

// MARK: - Other effects

nonisolated public struct WebSDKConsoleMessage: Sendable {
    public enum Level: String, Sendable { case log, info, warning, error, debug }
    public var level: Level
    public var text: String
    /// The calling script frame ("" / 0 when unknown).
    public var url: String
    public var line: Int
    public var column: Int
}

nonisolated public struct WebSDKScriptError: Sendable, Error, CustomStringConvertible {
    public var name: String
    public var message: String
    public var stack: String
    /// Where it was thrown ("" / 0 when unknown).
    public var url: String
    public var line: Int
    public var column: Int
    /// true for a promise rejection nothing handled, false for an exception nothing caught.
    public var isUnhandledRejection: Bool

    public init(name: String = "Error", message: String, stack: String = "", url: String = "", line: Int = 0,
                column: Int = 0, isUnhandledRejection: Bool = false) {
        self.name = name; self.message = message; self.stack = stack; self.url = url; self.line = line
        self.column = column; self.isUnhandledRejection = isUnhandledRejection
    }
    public var description: String { message.isEmpty ? name : "\(name): \(message)" }
}

nonisolated public struct WebSDKStorageChange: Sendable, Equatable {
    public enum Area: String, Sendable { case local, session }
    public var area: Area
    /// nil = the whole area was cleared.
    public var key: String?
    public var oldValue: String?
    public var newValue: String?
}

nonisolated public struct WebSDKElement: Sendable, Equatable {
    public var tagName: String
    public var attributes: [String: String]
    /// Markup of the element (opening tag and contents).
    public var outerHTML: String
}

nonisolated public enum WebSDKNavigationKind: String, Sendable {
    /// `location.href = …`, `location.assign`, `location.replace`, `location.reload`.
    case navigate
    /// `history.pushState` / `replaceState`, fragment changes, same-document traversal.
    case history
    /// `window.open`.
    case open
}

nonisolated public enum WebSDKDialogKind: String, Sendable { case alert, confirm, prompt, print }

/// One observable effect of a hosted script.
nonisolated public enum WebSDKEvent: Sendable {
    /// A request is about to be sent (after `requestHandler` decided; a blocked or answered request is reported too,
    /// followed by `.requestFailed` or the app's own `.response`).
    case request(WebSDKRequest)
    case response(WebSDKResponse)
    case requestFailed(requestID: Int, url: String, reason: String)
    /// A WebSocket frame the script sent (inbound frames are delivered to the script only).
    case webSocketSent(requestID: Int, text: String?, data: Data?)
    case console(WebSDKConsoleMessage)
    /// An exception nothing caught, or a promise rejection nothing handled.
    case error(WebSDKScriptError)
    case storage(WebSDKStorageChange)
    /// The script (or a response) changed cookies; `cookies` is the page's `document.cookie` afterwards.
    case cookies(String)
    /// `JustBridge.postMessage(name, body)` or `webkit.messageHandlers[name].postMessage(body)`.
    case message(name: String, body: WebSDKValue)
    /// A DOM event the app subscribed to with `WebSDK.addEventListener`.
    case domEvent(target: String, type: String, detail: WebSDKValue)
    /// The script inserted an element into the document (`<iframe>`, `<img>`, `<script>`, UI it would have drawn…).
    case elementInserted(WebSDKElement)
    /// The script asked to navigate. Nothing navigates: the page stays where it is.
    case navigation(kind: WebSDKNavigationKind, url: String)
    /// `alert` / `confirm` / `prompt` / `print`. Nothing is shown: confirm answers false, prompt answers null.
    case dialog(kind: WebSDKDialogKind, message: String)
}

nonisolated extension WebSDKEvent: CustomStringConvertible {
    public var description: String {
        switch self {
        case .request(let r):
            return "request #\(r.id) [\(r.kind.rawValue)] \(r.method) \(r.url)" + (r.body.map { " (\($0.count) bytes)" } ?? "")
        case .response(let r): return "response #\(r.requestID) \(r.status) \(r.url) (\(r.body.count) bytes)"
        case .requestFailed(let id, let url, let reason): return "requestFailed #\(id) \(url): \(reason)"
        case .webSocketSent(let id, let text, let data):
            return "webSocketSent #\(id) " + (text ?? "\(data?.count ?? 0) bytes")
        case .console(let m): return "console.\(m.level.rawValue): \(m.text)"
        case .error(let e): return (e.isUnhandledRejection ? "unhandled rejection: " : "uncaught: ") + e.description
        case .storage(let c):
            return "storage.\(c.area.rawValue) \(c.key ?? "(clear)") = \(c.newValue ?? "(removed)")"
        case .cookies(let c): return "cookies: \(c)"
        case .message(let name, let body): return "message \(name): \(body.json)"
        case .domEvent(let target, let type, let detail): return "domEvent \(target) \(type): \(detail.json)"
        case .elementInserted(let e): return "elementInserted \(e.outerHTML)"
        case .navigation(let kind, let url): return "navigation.\(kind.rawValue) \(url)"
        case .dialog(let kind, let message): return "dialog.\(kind.rawValue) \(message)"
        }
    }
}
