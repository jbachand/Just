// ScriptSources.swift — MISC-11: the evaluated text of every live script, by URL, keyed by its JustSource.
//
// Port of JeffJS's `JeffJSScriptSources`. Each compiled script keeps its text alive in a shared, refcounted
// `JustSource` (D40) as long as one of its functions lives (Function.prototype.toString, positions, lazy compile).
// This registry remembers, per script URL, that JustSource WITHOUT a reference (JeffJS held a weak reference): the
// source unregisters itself when its count reaches zero (`justSourceRelease` -> `unregister`, only for sources
// flagged `JustSourceFlags.registered`), so the registry never keeps a text alive. A host gets the exact text an
// `Error.stack` frame's line:col refers to without a second fetch (the JS unminifier in the app's console:
// `JustUnminifier.format(bytes:)`).
//
// Keys are the URL as stack frames print it (`justStackURL`: query and fragment stripped from a URL with a scheme);
// placeholder names (`<inline>`, `<eval>`, ...) and eval code are not registered. Two scripts with one stripped
// URL: the later wins.
//
// Threads: the table is behind a lock. A lookup copies the bytes under the lock; a source unregisters (under the
// lock) before its bytes are freed, so a copy never reads freed memory.
//
// Copyright (c) 2026 Jeff Bachand. MIT License; see the LICENSE file.

import Foundation

/// `JustSource.flags` bits.
nonisolated enum JustSourceFlags {
    /// The source is in `JustScriptSources` (its release must unregister it).
    static let registered: UInt32 = 1 << 0
    static let mutedErrors: UInt32 = 1 << 1
}

nonisolated public enum JustScriptSources {

    private struct Entry {
        let source: UnsafeMutablePointer<JustSource>
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var table: [String: Entry] = [:]
    /// URL key of every registered source (to unregister without the atom table).
    nonisolated(unsafe) private static var keys: [UnsafeMutablePointer<JustSource>: String] = [:]

    /// The URL a stack frame prints for `url` (JSC StackFrame::sourceURLStripped, as `justStackURL`).
    public static func stackFrameURL(_ url: String) -> String {
        guard url.contains("://") else { return url }
        if let q = url.firstIndex(where: { $0 == "?" || $0 == "#" }) { return String(url[..<q]) }
        return url
    }

    /// Called where a script's text becomes a JustSource for its compiled code (script and module compiles). Any
    /// thread; `url` is the filename the compile was given.
    static func register(_ source: UnsafeMutablePointer<JustSource>, url: String) {
        guard !url.isEmpty, !(url.hasPrefix("<") && url.hasSuffix(">")) else { return }
        let key = stackFrameURL(url)
        lock.lock(); defer { lock.unlock() }
        if let old = table[key] {
            if old.source == source { return }
            keys[old.source] = nil
            old.source.pointee.flags &= ~JustSourceFlags.registered
        }
        if let oldKey = keys[source], oldKey != key { table[oldKey] = nil }
        table[key] = Entry(source: source)
        keys[source] = key
        source.pointee.flags |= JustSourceFlags.registered
    }

    /// `justSourceRelease` at count zero, before the bytes are freed (sources flagged `registered` only).
    static func unregister(_ source: UnsafeMutablePointer<JustSource>) {
        lock.lock(); defer { lock.unlock() }
        source.pointee.flags &= ~JustSourceFlags.registered
        guard let key = keys.removeValue(forKey: source) else { return }
        if table[key]?.source == source { table[key] = nil }
    }

    /// A copy of the UTF-8 text of the live script named `url` (a stack frame's URL; query / fragment ignored on a
    /// URL with a scheme), or nil when no function of it is alive. Any thread.
    public static func sourceBytes(forURL url: String) -> [UInt8]? {
        let key = stackFrameURL(url)
        lock.lock(); defer { lock.unlock() }
        guard let e = table[key] else { return nil }
        return Array(UnsafeBufferPointer(start: e.source.pointee.bytes, count: e.source.pointee.count))
    }

    /// The text of the live script named `url` as a String (see `sourceBytes(forURL:)`).
    public static func sourceText(forURL url: String) -> String? {
        sourceBytes(forURL: url).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Byte size of the live script named `url` (no copy), or nil.
    public static func sourceByteCount(forURL url: String) -> Int? {
        let key = stackFrameURL(url)
        lock.lock(); defer { lock.unlock() }
        return table[key]?.source.pointee.count
    }

    /// The live script named `url`, formatted (`JustUnminifier.format(bytes:)` over a copy of its text), or nil.
    public static func unminified(forURL url: String, options: JustUnminifyOptions = JustUnminifyOptions()) -> JustUnminified? {
        sourceBytes(forURL: url).map { JustUnminifier.format(bytes: $0, options: options) }
    }

    /// URLs with a live text (diagnostics), sorted.
    public static var liveURLs: [String] {
        lock.lock(); defer { lock.unlock() }
        return table.keys.sorted()
    }
}
