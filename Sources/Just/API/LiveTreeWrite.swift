// LiveTreeWrite.swift: `JustLiveDocumentWriter`, a `JustLiveTree` document parsed as its HTML arrives (network
// chunks, `document.write`), with parser-inserted scripts handed to the embedder at their end tag.
//
// The parser is DOM/HTMLStreamParser.swift (the one-shot parser's tokenizer and tree builder kept between calls, a
// token whose outcome could still change with more input waits for it): it builds straight into the document, no
// re-parse and no node moves, and any chunking of an input gives the tree `parseDocument` gives.
//
// USE (the WHATWG model; the embedder owns script semantics):
//   let w = JustLiveDocumentWriter(tree: t, document: doc)
//   w.write(chunk)                      network input, any split (mid-tag, mid-entity, inside <script>/<style> text)
//   loop: switch w.advance() {
//     case .inputNeeded: wait for the next chunk (or the script that blocks parsing)
//     case .script(let el): prepare `el` (HTML "prepare the script element"); a parser-blocking script runs inside
//          w.duringScript { ... }: its `document.write(s)` is w.write(s, atInsertionPoint: true) followed by
//          w.advance() calls (the nested parse stops at the insertion point; a script found there is reported the
//          same way and runs after the writing script returns, as in a browser)
//     case .finished: EOF processed (after closeInput(), outside any script) }
//   w.closeInput()                      end of input
//
// THREADS: every call takes the tree's lock for its whole duration (`advance` holds it while it parses what it
// has); renderers that read the tree meanwhile see it before or after a call. Each `advance` that changed the tree
// moves `version` / `globalEpoch` and reports one `.childList` mutation on the document to `mutationHook`.
// RETENTION: the writer keeps the tree alive; the nodes it builds live in the document (the tree edge). The script
// element `.script` names is alive when returned (it is in the tree unless a later write moves it out).
// Debug: env `JUST_STREAM_PARSE_DEBUG=1` prints one `[JustStream]` line per finished parse.

import Foundation

nonisolated public final class JustLiveDocumentWriter: @unchecked Sendable {

    public enum Progress: Sendable, Equatable {
        /// Everything received has been parsed (up to the insertion point while a script runs).
        case inputNeeded
        /// A parser-inserted `<script>`'s end tag was processed: prepare / run it, then call `advance()` again.
        case script(JustLiveID)
        /// End of input processed: the document is complete (open elements closed).
        case finished
    }

    public let tree: JustLiveTree
    public let document: JustLiveID
    private let parser: JustHTMLStreamParser?
    private let mayShadow: Bool
    private var shadowTail: [UInt8] = []      // legacy scan
    private var shadowMatch = 0               // bytes of "shadowrootmode" matched so far
    private var sawShadowRoot = false
    private var bytesIn = 0
    private var advances = 0
    private var lockWaitNs: UInt64 = 0      // debug: time `advance` waited for the tree's lock
    private var holdNs: UInt64 = 0          // debug: time `advance` held it
    private static let debug = ProcessInfo.processInfo.environment["JUST_STREAM_PARSE_DEBUG"] == "1"

    /// A writer for `document` (a document node of `tree`, normally empty: `createDocument()` or after
    /// `removeAllChildren`). `scriptingEnabled`: `<noscript>` is raw text. `declarativeShadowRoots`:
    /// `<template shadowrootmode>` becomes a shadow root. When `document` is not a live document every call does
    /// nothing and `advance()` answers `.finished`.
    public init(tree: JustLiveTree, document: JustLiveID, scriptingEnabled: Bool = true,
                declarativeShadowRoots: Bool = true) {
        self.tree = tree
        self.document = document
        mayShadow = declarativeShadowRoots
        parser = tree.withLock {
            guard let d = tree.streamNode(document), d.isDocument else { return nil }
            return JustHTMLStreamParser(arena: tree.streamArena, document: d,
                                        options: JustHTMLParseOptions(scriptingEnabled: scriptingEnabled,
                                                                      allowDeclarativeShadowRoots: declarativeShadowRoots))
        }
    }

    deinit {
        tree.withLock { parser?.close() }
    }

    /// Input. `atInsertionPoint: false` appends to the end (the network stream; ignored after `closeInput`);
    /// `true` inserts at the insertion point of the running script (`document.write`; appends when no script runs).
    public func write(_ html: String, atInsertionPoint: Bool = false) {
        guard let parser else { return }
        if mayShadow, !sawShadowRoot { noteShadowRootText(html) }
        bytesIn += html.utf8.count
        tree.withLock { parser.write(html, atInsertionPoint: atInsertionPoint) }
    }

    /// End of the network input. The next `advance()` outside a script finishes the document.
    public func closeInput() {
        guard let parser else { return }
        tree.withLock { parser.closeInput() }
    }

    /// Runs a parser-inserted script: the insertion point is just after its end tag for the duration of `run`.
    public func duringScript<T>(_ run: () throws -> T) rethrows -> T {
        guard let parser else { return try run() }
        // Not under the lock: the script calls back into the tree and the writer.
        return try parser.duringScript(run)
    }

    /// Parses what is available. See `Progress`.
    public func advance() -> Progress {
        guard let parser else { return .finished }
        advances += 1
        let tCall = Self.debug ? DispatchTime.now().uptimeNanoseconds : 0
        return tree.withLock {
            let tIn = Self.debug ? DispatchTime.now().uptimeNanoseconds : 0
            defer { if Self.debug { lockWaitNs &+= tIn &- tCall; holdNs &+= DispatchTime.now().uptimeNanoseconds &- tIn } }
            let arena = tree.streamArena
            let v0 = arena.version
            let result = parser.advance()
            if arena.version != v0 || { if case .finished = result { return true }; return false }() {
                tree.streamDidWrite(document, mayDeclareShadowRoots: sawShadowRoot)
            }
            switch result {
            case .inputNeeded: return .inputNeeded
            case .script(let el): return .script(JustLiveID(raw: el.id.raw))
            case .finished:
                if Self.debug {
                    print("[JustStream] finished: \(bytesIn) bytes, \(parser.tokens) tokens, \(parser.rollbacks) waits, \(advances) advances, lock wait \(Double(lockWaitNs) / 1e6) ms, held \(Double(holdNs) / 1e6) ms")
                }
                return .finished
            }
        }
    }

    /// True once `advance()` returned `.finished`.
    public var isFinished: Bool { tree.withLock { parser?.isFinished ?? true } }
    /// Input bytes received and not parsed yet (a token waiting for its end, or input after a blocking script).
    public var pendingBytes: Int { tree.withLock { parser?.pendingBytes ?? 0 } }

    /// Sets `sawShadowRoot` once the input (across chunk boundaries) contains `shadowrootmode` (ASCII case-insensitive):
    /// a matcher over the bytes, no copy. `JUST_STREAM_SHADOW_SCAN_LEGACY=1`: the old copy-and-compare scan.
    private func noteShadowRootText(_ html: String) {
        if Self.shadowScanLegacy { noteShadowRootTextLegacy(html); return }
        // "shadowrootmode" has no proper prefix that is also a suffix of a longer prefix, so a mismatch restarts
        // at 0 (or 1 when the byte is the first letter).
        var m = shadowMatch
        for b in html.utf8 {
            let l = (b >= 0x41 && b <= 0x5A) ? b | 0x20 : b
            if l == Self.shadowNeedle[m] {
                m += 1
                if m == Self.shadowNeedle.count { sawShadowRoot = true; return }
            } else {
                m = l == Self.shadowNeedle[0] ? 1 : 0
            }
        }
        shadowMatch = m
    }
    private static let shadowNeedle: [UInt8] = Array("shadowrootmode".utf8)
    private static let shadowScanLegacy: Bool = {
        let on = ProcessInfo.processInfo.environment["JUST_STREAM_SHADOW_SCAN_LEGACY"] == "1"
        if on { print("[JustStream] shadowrootmode scan: legacy copy-and-compare (JUST_STREAM_SHADOW_SCAN_LEGACY=1)") }
        return on
    }()

    private func noteShadowRootTextLegacy(_ html: String) {
        let needle = Self.shadowNeedle
        var bytes = shadowTail
        bytes.append(contentsOf: html.utf8.lazy.map { ($0 >= 0x41 && $0 <= 0x5A) ? $0 | 0x20 : $0 })
        if bytes.count >= needle.count {
            var i = 0
            while i + needle.count <= bytes.count {
                if bytes[i] == needle[0], Array(bytes[i ..< i + needle.count]) == needle { sawShadowRoot = true; return }
                i += 1
            }
        }
        shadowTail = Array(bytes.suffix(needle.count - 1))
    }
}
