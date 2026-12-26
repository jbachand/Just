// WebSDKHost.swift — the app's entry point.
//
//     let host = WebSDKHost()
//     let analytics = try await host.load(.url("https://cdn.vendor.com/sdk.js"),
//                                         page: "https://app.example.com/")
//     analytics.onEvent = { event in print(event) }
//     try await analytics.call("vendor.track", ["checkout", ["total": 42]])
//
// A host is configuration plus the list of what it loaded. Each `WebSDK` is one headless page with its own JS
// thread, heap, cookies and document, so a script that hangs or throws does not touch the others, and the app can
// host as many as it wants. Pages of the same origin share localStorage, as tabs of one site do.

import Foundation
#if canImport(Android)
import Android
#endif
import Just
#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif

/// A script to run in a page.
nonisolated public struct WebSDKScript: Sendable {
    public enum Source: Sendable {
        /// Fetched like a `<script src>` (reported as a `.script` request, answerable by `requestHandler`).
        case url(String)
        /// A file on the device (a script bundled with the app).
        case file(URL)
        /// Source text.
        case text(String)
        /// A `.justbc` file the app's own build made from the script (`just --compile`), with the source file to
        /// run instead when this build cannot run it. See `WebSDKScript.precompiled`.
        case bytecode(URL, source: URL?)
    }
    public var source: Source
    /// Attributes of the `<script>` element (`data-*` configuration many snippets read from `document.currentScript`).
    public var attributes: [String: String]
    /// Run as an ES module (`<script type="module">`).
    public var isModule: Bool

    public init(_ source: Source, attributes: [String: String] = [:], isModule: Bool = false) {
        self.source = source; self.attributes = attributes; self.isModule = isModule
    }
    public static func url(_ url: String, attributes: [String: String] = [:]) -> WebSDKScript {
        WebSDKScript(.url(url), attributes: attributes)
    }
    public static func file(_ url: URL, attributes: [String: String] = [:]) -> WebSDKScript {
        WebSDKScript(.file(url), attributes: attributes)
    }
    public static func text(_ source: String, attributes: [String: String] = [:]) -> WebSDKScript {
        WebSDKScript(.text(source), attributes: attributes)
    }
    /// A script compiled ahead of time to Just bytecode: nothing is parsed or compiled on the device. The file must
    /// come from the app's own build (bundle it; never load bytecode that was downloaded: it is trusted input). It
    /// runs on any build of its instruction set (`JustBytecode.isa`); otherwise the source stored in it runs, or,
    /// for a file with its source stripped, `source`; without either the load throws. Classic scripts only, and it runs as plain global code (no `document.currentScript`).
    public static func precompiled(_ bytecode: URL, source: URL? = nil) -> WebSDKScript {
        WebSDKScript(.bytecode(bytecode, source: source))
    }
}

nonisolated public enum WebSDKError: Error, CustomStringConvertible {
    /// A script could not be fetched or read.
    case scriptLoadFailed(String)
    /// The script threw (evaluate / call), or the promise it returned was rejected.
    case script(WebSDKScriptError)
    /// The page was closed.
    case closed
    case invalidPageURL(String)

    public var description: String {
        switch self {
        case .scriptLoadFailed(let what): return "The script could not be loaded: \(what)"
        case .script(let e): return e.description
        case .closed: return "The page is closed"
        case .invalidPageURL(let u): return "Not an http(s) page URL: \(u)"
        }
    }
}

nonisolated public final class WebSDKHost: @unchecked Sendable {

    /// The version of this package (part of the default User-Agent).
    public static let version = "0.4"

    public struct Configuration: Sendable {
        /// The app's name and version, as the default User-Agent states them.
        public var appName: String
        public var appVersion: String
        /// The User-Agent of every request and of `navigator.userAgent`. nil = an honest default naming Just, the OS
        /// and the app: `Mozilla/5.0 (iOS 18.2) Just/0.4 MyApp/3.1`. This runtime is not a browser and does not
        /// claim to be one; set this to your app's own UA string, not to a browser's.
        public var userAgent: String?
        /// `navigator.languages`.
        public var languages: [String]
        /// Where localStorage and persistent cookies are kept between launches. nil = in memory only.
        public var storageDirectory: URL?
        /// The queue `onEvent`, message handlers and event listeners are called on.
        public var callbackQueue: DispatchQueue
        /// Apply the browser's same-origin policy to cross-origin responses. Off by default: the scripts are ones
        /// the app chose to run, as it would link a native SDK, and their vendors' endpoints rarely allow the app's
        /// page origin. Requests still carry an honest `Origin`.
        public var enforcesCORS: Bool
        /// Heap limit per page in bytes (0 = none). A script that exceeds it is terminated.
        public var memoryLimit: Int
        /// Follow the app's foreground / background state: pages become `hidden` in the background (most analytics
        /// SDKs flush then) and `visible` again in the foreground. UIKit platforms only.
        public var followsAppLifecycle: Bool

        public init() {
            let info = Bundle.main.infoDictionary
            appName = (info?["CFBundleName"] as? String) ?? ProcessInfo.processInfo.processName
            appVersion = (info?["CFBundleShortVersionString"] as? String) ?? "0"
            userAgent = nil
            languages = Locale.preferredLanguages.isEmpty ? ["en-US"] : Locale.preferredLanguages
            storageDirectory = nil
            callbackQueue = .main
            enforcesCORS = false
            memoryLimit = 0
            followsAppLifecycle = true
        }
    }

    public let configuration: Configuration
    let localStore: JustWebStorageStore
    private let lock = NSLock()
    private var pages: [WebSDK] = []
    private var observers: [NSObjectProtocol] = []

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        if let directory = configuration.storageDirectory {
            localStore = WebSDKFileStorage(directory: directory)
        } else {
            localStore = JustMemoryWebStorage()
        }
        observeLifecycle()
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        for p in loaded { p.close() }
    }

    /// The operating system's name, as the User-Agent and `navigator.platform` state it.
    static var platformName: String {
        #if os(iOS)
        return "iOS"
        #elseif os(watchOS)
        return "watchOS"
        #elseif os(tvOS)
        return "tvOS"
        #elseif os(visionOS)
        return "visionOS"
        #elseif os(macOS)
        return "macOS"
        #elseif os(Android)
        return "Android"
        #else
        return "Linux"
        #endif
    }

    /// `navigator.userAgent` and the `User-Agent` header.
    public var userAgent: String {
        if let ua = configuration.userAgent { return ua }
        #if os(Android)
        // operatingSystemVersion is the kernel's on Android; the user-facing release is ro.build.version.release.
        var buf = [CChar](repeating: 0, count: 92)
        let release = __system_property_get("ro.build.version.release", &buf) > 0 ? String(cString: buf) : "0"
        let os = "Android \(release)"
        #else
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let os = "\(WebSDKHost.platformName) \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
        #endif
        let app = configuration.appName.filter { !$0.isWhitespace && $0 != "/" }
        return "Mozilla/5.0 (\(os)) Just/\(WebSDKHost.version) \(app.isEmpty ? "App" : app)/\(configuration.appVersion)"
    }

    // MARK: Loading

    /// The pages this host loaded and has not closed.
    public var loaded: [WebSDK] {
        lock.lock(); defer { lock.unlock() }
        return pages
    }

    /// Opens a headless page at `page` (the URL the scripts believe they run on: their origin for storage, cookies,
    /// `Referer` and `Origin`) and runs `scripts` in order, as `<script>` tags in its head would. Returns when the
    /// last script has run and the page's `load` event has fired. A script that cannot be fetched throws; a script
    /// that throws while running does not (it is reported as an `.error` event, as a browser logs it and goes on).
    ///
    /// `prepare` runs before the first script: the place to set `onEvent` and `requestHandler` so nothing is missed.
    public func load(_ scripts: [WebSDKScript], page: String, name: String? = nil, title: String? = nil,
                     prepare: ((WebSDK) -> Void)? = nil) async throws -> WebSDK {
        guard let url = URL(string: page), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host != nil else {
            throw WebSDKError.invalidPageURL(page)
        }
        let sdk = WebSDK(host: self, name: name ?? url.host ?? page, pageURL: url.absoluteString, title: title)
        remember(sdk)
        prepare?(sdk)
        do {
            try await sdk.start(scripts)
        } catch {
            sdk.close()
            throw error
        }
        return sdk
    }

    /// One script in a page of its own.
    public func load(_ script: WebSDKScript, page: String, name: String? = nil,
                     prepare: ((WebSDK) -> Void)? = nil) async throws -> WebSDK {
        try await load([script], page: page, name: name, prepare: prepare)
    }

    private func remember(_ sdk: WebSDK) {
        lock.lock(); pages.append(sdk); lock.unlock()
    }

    func forget(_ sdk: WebSDK) {
        lock.lock(); pages.removeAll { $0 === sdk }; lock.unlock()
    }

    /// Closes every page.
    public func closeAll() {
        for p in loaded { p.close() }
    }

    // MARK: App state

    /// Tells every page the app went to the background (`document.visibilityState` becomes `hidden` and
    /// `visibilitychange` fires) or came back.
    public func setVisible(_ visible: Bool) {
        for p in loaded { p.setVisible(visible) }
    }

    /// Tells every page the device went offline / online (`navigator.onLine`, `online` / `offline` events).
    public func setOnline(_ online: Bool) {
        for p in loaded { p.setOnline(online) }
    }

    private func observeLifecycle() {
        #if canImport(UIKit) && !os(watchOS)
        guard configuration.followsAppLifecycle else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.setVisible(false)
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.setVisible(true)
        })
        #endif
    }
}
