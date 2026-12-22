// just-sdk — runs web SDKs / scripts headless with JustSDK and prints every event they produce.
//
//   just-sdk --page https://app.example.com/ --script https://cdn.vendor.com/sdk.js \
//            [--script more.js] [--inline 'vendor.init("key")'] [--eval 'vendor.track("x")'] \
//            [--offline] [--hide] [--wait 3] [--json] [--quiet-bodies]
//
//   --page URL       the page the scripts believe they run on (origin for storage, cookies, Referer)
//   --script X       a script URL or a local file, run in order as <script> tags
//   --inline JS      an inline <script> (run in order with --script)
//   --eval JS        evaluated after the page's load event; the result is printed
//   --offline        answer every request except script loads locally (204; a 1x1 GIF for images), so the SDK's
//                    payloads are captured and nothing is sent to its vendor
//   --respond S=BODY answer requests whose URL contains S with BODY (status 200, JSON) instead of sending them
//   --hide           after the wait, make the page hidden (visibilitychange: SDKs flush) and wait one more second
//   --wait SECONDS   how long to let the page run after loading (default 2)
//   --json           one JSON object per event instead of text

import Foundation
import JustSDK

nonisolated func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

nonisolated let transparentGIF = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00,
                                       0xFF, 0xFF, 0xFF, 0x21, 0xF9, 0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0x2C, 0x00, 0x00, 0x00, 0x00,
                                       0x01, 0x00, 0x01, 0x00, 0x00, 0x02, 0x02, 0x44, 0x01, 0x00, 0x3B])

nonisolated func eventJSON(_ event: WebSDKEvent) -> WebSDKValue {
    func headers(_ h: [(name: String, value: String)]) -> WebSDKValue {
        .array(h.map { .array([.string($0.name), .string($0.value)]) })
    }
    switch event {
    case .request(let r):
        return ["event": "request", "id": .number(Double(r.id)), "kind": .string(r.kind.rawValue), "method": .string(r.method),
                "url": .string(r.url), "headers": headers(r.headers), "body": r.bodyText.map { .string($0) } ?? .null,
                "bodyBytes": .number(Double(r.body?.count ?? 0))]
    case .response(let r):
        return ["event": "response", "id": .number(Double(r.requestID)), "status": .number(Double(r.status)),
                "url": .string(r.url), "bodyBytes": .number(Double(r.body.count))]
    case .requestFailed(let id, let url, let reason):
        return ["event": "requestFailed", "id": .number(Double(id)), "url": .string(url), "reason": .string(reason)]
    case .webSocketSent(let id, let text, let data):
        return ["event": "webSocketSent", "id": .number(Double(id)), "text": text.map { .string($0) } ?? .null,
                "bytes": .number(Double(data?.count ?? 0))]
    case .console(let m):
        return ["event": "console", "level": .string(m.level.rawValue), "text": .string(m.text)]
    case .error(let e):
        return ["event": "error", "name": .string(e.name), "message": .string(e.message), "stack": .string(e.stack),
                "url": .string(e.url), "line": .number(Double(e.line)), "unhandledRejection": .bool(e.isUnhandledRejection)]
    case .storage(let c):
        return ["event": "storage", "area": .string(c.area.rawValue), "key": c.key.map { .string($0) } ?? .null,
                "newValue": c.newValue.map { .string($0) } ?? .null]
    case .cookies(let c): return ["event": "cookies", "cookie": .string(c)]
    case .message(let name, let body): return ["event": "message", "name": .string(name), "body": body]
    case .domEvent(let target, let type, let detail):
        return ["event": "domEvent", "target": .string(target), "type": .string(type), "detail": detail]
    case .elementInserted(let e): return ["event": "elementInserted", "html": .string(e.outerHTML)]
    case .navigation(let kind, let url): return ["event": "navigation", "kind": .string(kind.rawValue), "url": .string(url)]
    case .dialog(let kind, let message): return ["event": "dialog", "kind": .string(kind.rawValue), "message": .string(message)]
    }
}

nonisolated func eventText(_ event: WebSDKEvent) -> String {
    if case .request(let r) = event, let body = r.bodyText, !body.isEmpty {
        let shown = body.count > 600 ? String(body.prefix(600)) + "… (\(body.count) chars)" : body
        return "\(event)\n    body: \(shown)"
    }
    return "\(event)"
}

nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    func add(_ key: String) { lock.lock(); counts[key, default: 0] += 1; lock.unlock() }
    var summary: String {
        lock.lock(); defer { lock.unlock() }
        return counts.keys.sorted().map { "\($0) \(counts[$0]!)" }.joined(separator: ", ")
    }
}

nonisolated func runMain() async -> Int32 {
    var args = Array(CommandLine.arguments.dropFirst())
    var page: String?
    var scripts: [WebSDKScript] = []
    var evals: [String] = []
    var offline = false, hide = false, jsonFlag = false
    var wait = 2.0
    var canned: [(match: String, body: String)] = []
    func value(_ flag: String) -> String {
        guard !args.isEmpty else { fail("\(flag) needs a value") }
        return args.removeFirst()
    }
    while !args.isEmpty {
        let flag = args.removeFirst()
        switch flag {
        case "--page": page = value(flag)
        case "--script":
            let v = value(flag)
            if v.hasPrefix("http://") || v.hasPrefix("https://") { scripts.append(.url(v)) }
            else { scripts.append(.file(URL(fileURLWithPath: v))) }
        case "--inline": scripts.append(.text(value(flag)))
        case "--eval": evals.append(value(flag))
        case "--offline": offline = true
        case "--respond":
            let v = value(flag)
            guard let eq = v.firstIndex(of: "=") else { fail("--respond needs URL-PART=BODY") }
            canned.append((String(v[..<eq]), String(v[v.index(after: eq)...])))
        case "--hide": hide = true
        case "--json": jsonFlag = true
        case "--wait": wait = Double(value(flag)) ?? 2
        default: fail("unknown argument \(flag)\nusage: just-sdk --page URL [--script URL|FILE]... [--inline JS]... [--eval JS]... [--offline] [--hide] [--wait S] [--json]")
        }
    }
    let json = jsonFlag
    guard let page else { fail("usage: just-sdk --page URL [--script URL|FILE]... [--inline JS]... [--eval JS]... [--offline] [--hide] [--wait S] [--json]") }

    var configuration = WebSDKHost.Configuration()
    configuration.appName = "just-sdk"
    configuration.appVersion = WebSDKHost.version
    configuration.callbackQueue = DispatchQueue(label: "just-sdk.events")
    let host = WebSDKHost(configuration: configuration)
    let counter = Counter()
    let output = DispatchQueue(label: "just-sdk.output")
    @Sendable func line(_ s: String) { output.async { print(s); fflush(stdout) } }

    let sdk: WebSDK
    do {
        sdk = try await host.load(scripts, page: page) { sdk in
            sdk.onEvent = { event in
                counter.add(eventJSON(event)["event"]?.stringValue ?? "?")
                line(json ? eventJSON(event).json : eventText(event))
            }
            let answers = canned
            let offline = offline
            if offline || !answers.isEmpty {
                sdk.requestHandler = { request in
                    if request.kind != .script, let hit = answers.first(where: { request.url.contains($0.match) }) {
                        return .respond(WebSDKResponse(status: 200, headers: [("Content-Type", "application/json")],
                                                       body: Data(hit.body.utf8)))
                    }
                    guard offline else { return .proceed }
                    switch request.kind {
                    case .script: return .proceed
                    case .image: return .respond(WebSDKResponse(status: 200, headers: [("Content-Type", "image/gif")], body: transparentGIF))
                    case .webSocket, .eventSource: return .block
                    case .http: return .respond(.noContent)
                    }
                }
            }
        }
    } catch {
        fail("load failed: \(error)")
    }
    if !json { line("-- loaded \(scripts.count) script(s) in \(page) as \(sdk.userAgent)") }
    var status: Int32 = 0
    for source in evals {
        do {
            let v = try await sdk.evaluate(source)
            line(json ? (["event": "evaluate", "result": v] as WebSDKValue).json : "evaluate => \(v.json)")
        } catch {
            line(json ? (["event": "evaluate", "error": .string("\(error)")] as WebSDKValue).json : "evaluate threw: \(error)")
            status = 1
        }
    }
    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
    if hide {
        if !json { line("-- page hidden") }
        sdk.setVisible(false)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
    }
    sdk.close()
    try? await Task.sleep(nanoseconds: 300_000_000)
    configuration.callbackQueue.sync {}
    output.sync {}
    if !json { print("-- events: \(counter.summary)") }
    return status
}

nonisolated let exitCode = await runMain()
exit(exitCode)
