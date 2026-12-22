// Net/EventStreamParser.swift — BRG-14: the text/event-stream interpreter (HTML §9.2.6 "Parsing an event stream",
// §9.2.7 "Interpreting an event stream"). Pure Swift, no engine dependency: bytes in, events out.
//
// * UTF-8 decode with replacement (lines are split on the bytes CR / LF / CRLF first, which never occur inside a
//   multi-byte sequence, so decoding per line equals decoding the stream); one leading BOM per stream is dropped;
//   a CR at the end of a chunk swallows an LF at the start of the next.
// * Fields: `event`, `data` (value + LF appended), `id` (ignored when the value contains U+0000), `retry` (ASCII
//   digits only); a line starting with ':' is a comment; the first ':' splits name and value, one leading space of the
//   value is dropped; a line without ':' is a field with an empty value; unknown fields are ignored.
// * Dispatch (blank line): the last event ID string takes the ID buffer (even when no data follows); empty data =
//   nothing dispatched; one trailing LF is removed from data; type = the event type buffer or "message".
// * End of stream: an incomplete line / event is discarded (`beginStream` for the next connection).
// The ID buffer of a new stream starts at the persisted last event ID string (WebKit keeps it across reconnections),
// so a stream that dispatches without an `id` field does not reset it.

import Foundation

nonisolated struct JustEventStreamParser {
    nonisolated struct Event: Equatable {
        var type: String
        var data: String
        var lastEventId: String
    }

    /// The EventSource's "last event ID string" (persists across streams).
    var lastEventId = ""
    /// The reconnection time a `retry` field set (ms), nil until one did.
    var reconnectionTime: Int? = nil

    private var idBuffer = ""
    private var dataBuffer = ""
    private var eventType = ""
    private var line: [UInt8] = []
    private var afterCR = false
    private var bomPending: [UInt8] = []
    private var bomChecked = false

    /// A new stream (connection): line, data and type buffers cleared, BOM check re-armed.
    mutating func beginStream() {
        line = []; afterCR = false; dataBuffer = ""; eventType = ""; idBuffer = lastEventId
        bomPending = []; bomChecked = false
    }

    /// Feeds body bytes; returns the events dispatched by them, in order.
    mutating func feed<S: Sequence>(_ bytes: S) -> [Event] where S.Element == UInt8 {
        var out: [Event] = []
        if !bomChecked {
            bomPending.append(contentsOf: bytes)
            let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
            let n = min(bomPending.count, 3)
            if Array(bomPending.prefix(n)) == Array(bom.prefix(n)) && bomPending.count < 3 { return out }
            bomChecked = true
            let rest = bomPending.starts(with: bom) ? Array(bomPending.dropFirst(3)) : bomPending
            bomPending = []
            for b in rest { step(b, &out) }
            return out
        }
        for b in bytes { step(b, &out) }
        return out
    }

    private mutating func step(_ b: UInt8, _ out: inout [Event]) {
        if afterCR {
            afterCR = false
            if b == 0x0A { return }
        }
        if b == 0x0D { processLine(&out); afterCR = true }
        else if b == 0x0A { processLine(&out) }
        else { line.append(b) }
    }

    private mutating func processLine(_ out: inout [Event]) {
        let bytes = line
        line.removeAll(keepingCapacity: true)
        if bytes.isEmpty { dispatch(&out); return }
        if bytes[0] == 0x3A { return }                                   // comment
        let field: String, value: String
        if let c = bytes.firstIndex(of: 0x3A) {
            field = String(decoding: bytes[..<c], as: UTF8.self)
            var v = c + 1
            if v < bytes.count && bytes[v] == 0x20 { v += 1 }
            value = String(decoding: bytes[v...], as: UTF8.self)
        } else {
            field = String(decoding: bytes, as: UTF8.self)
            value = ""
        }
        switch field {
        case "event": eventType = value
        case "data": dataBuffer += value; dataBuffer += "\n"
        case "id": if !value.unicodeScalars.contains("\u{0}") { idBuffer = value }
        case "retry":
            if !value.isEmpty, value.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) {
                reconnectionTime = Int(value) ?? Int(Int32.max)
            }
        default: break
        }
    }

    private mutating func dispatch(_ out: inout [Event]) {
        lastEventId = idBuffer
        if dataBuffer.isEmpty { eventType = ""; return }
        if dataBuffer.hasSuffix("\n") { dataBuffer.removeLast() }
        out.append(Event(type: eventType.isEmpty ? "message" : eventType, data: dataBuffer, lastEventId: lastEventId))
        dataBuffer = ""; eventType = ""
    }
}

/// The MIME type essence of a `Content-Type` value (lowercased, parameters and whitespace dropped).
nonisolated func justMIMEEssence(_ v: String?) -> String {
    guard let v else { return "" }
    let head = v.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
    return head.trimmingCharacters(in: .whitespaces).lowercased()
}
