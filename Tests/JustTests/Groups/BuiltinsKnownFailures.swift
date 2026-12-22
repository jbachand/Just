// BuiltinsKnownFailures.swift: TEST-04. The ported builtin cases Just fails today, per group, as the runner's exact
// failure message (code prefix => expected JeffJS value, got Just's actual output). See BuiltinsSupport.swift.

nonisolated enum JustBuiltinsKnownFailures {
    nonisolated(unsafe) static var hits = 0

    static let list: [String: [String]] = [
        // JeffJS accepted a separator right after the radix prefix; the spec (NumericLiteralSeparator only between
        // digits) and JSC reject it, as Just does.
        "BigInt": [
            "String(0x_ff_ffn) => expected '65535', exception: SyntaxError: No hexadecimal digits after '0x'",
        ],
        // The snippet uses `return` at top level, which JeffJS's eval accepted; Just (like JSC) rejects it.
        "BuiltinGaps": [
            "    function rd6() {}\n    Object.defineProperty(rd6, 'name', => expected true, got exception: SyntaxError: Return statements are only valid inside functions.",
        ],
        // `__uspEntries` is the slot of JeffJS's JS URLSearchParams polyfill; Just's URLSearchParams is native
        // (BRG URL) and has no such property. `p._entries === undefined` holds.
        "WebAPIGaps": [
            "var p = new URLSearchParams(\"a=1\");\np._entries === undefined => expected true, got false",
        ],
    ]
}
