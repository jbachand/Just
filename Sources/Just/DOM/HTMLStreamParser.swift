// HTMLStreamParser.swift: the HTML parser fed in pieces (network chunks, `document.write`), building straight into a
// document of the node arena: the same tokenizer and tree builder as `JustHTMLParser.parse`, kept between calls.
//
// PUBLIC (to the module) API: `JustHTMLStreamParser`
//   init(arena:document:options:)       tree construction into `document` (normally empty; not retained: the caller
//                                       keeps it alive)
//   write(_:atInsertionPoint:)          false: append to the end of the input (the network); true: insert at the
//                                       script insertion point (HTML §8.4.3 document.write step 6) while a script runs
//                                       (`duringScript`), else append
//   closeInput()                        end of the network input (EOF once everything before it is parsed)
//   duringScript(_:)                    runs a parser-inserted script: the insertion point is set just after its
//                                       end tag, and `advance()` inside parses only up to it (the nested parse of a
//                                       `document.write`); restored after
//   advance() -> .inputNeeded | .script(element) | .finished
//                                       parses what it can. `.script`: an HTML `</script>` was just processed (HTML
//                                       §13.2.6.4.8, "An end tag whose tag name is script"); the embedder prepares /
//                                       runs it and calls `advance()` again. `.finished`: EOF processed (after
//                                       `closeInput`, outside any script).
//   close()                             drops every reference the builder holds (also done by `.finished`)
//
// INCREMENTAL TOKENIZING. The tokenizer is pull-driven over a byte buffer. Each token is tried on the input up to
// the limit (the insertion point while a script runs, else everything received); a token whose outcome could still
// depend on bytes that have not arrived is rolled back (the tokenizer's position and content state restored) and
// retried when more input comes. A token is final when the tokenizer stopped before the limit; at the limit, start
// and end tags (only ever returned once their `>` was read), a DOCTYPE or bogus comment ending in `>`, a comment
// ending in `-->` / `--!>`, a CDATA section ending in `]]>` and PLAINTEXT text are final. Text at the limit is cut
// before a trailing character reference (`&` + name / number so far) and, in RCDATA / RAWTEXT, before a trailing
// `<` that could start the appropriate end tag; script data text waits for its end tag (its escape state is per
// token). The tree builder sees only final tokens, and a character run split in two is the same characters, so any
// chunking of an input builds the tree the one-shot parse builds (DOM/HTMLStreamParserTests).
//   * Input is normalised as it arrives: a leading BOM of the first network chunk is dropped, CR LF and lone CR
//     become LF (a CR that ends a network chunk eats an LF that starts the next one).
//   * A rolled-back token records what it needs (`>` for a tag / comment / DOCTYPE, `<` for raw text); while the new
//     bytes do not contain it, `advance()` does not retry (a long script or comment arriving in many chunks is
//     scanned about once per chunk that can finish it).
//   * Consumed input is dropped from the buffer front once it is large.
//
// Quirks mode is written to the document after every `advance()` (the one-shot parse writes it at the end).
// All declarations are `nonisolated`; the class is not thread-safe (JustLiveDocumentWriter adds the tree lock).

import Foundation

nonisolated final class JustHTMLStreamParser {

    enum Progress {
        case inputNeeded
        case script(JustNodeRef)
        case finished
    }

    private let arena: JustArena
    private let document: JustNodeRef
    private let names: UnsafeMutablePointer<JustHTMLNameTable>
    private var builder: JustHTMLTreeBuilder
    private var closed = false          // builder references dropped

    private var buf = JustHTMLByteBuf(capacity: 4096)
    /// Insertion points, innermost last (absolute offsets in `buf`).
    private var insertionPoints: [Int] = []
    private var closing = false
    private var finished = false
    private var sawNetworkInput = false
    private var networkEndsWithCR = false

    /// A rolled-back token: retried only once `buf[from..<limit]` has `need` (any new byte when nil).
    private struct Stall { var limit: Int; var from: Int; var need: UInt8? }
    private var stall: Stall?

    /// Tokens accepted so far (diagnostics).
    private(set) var tokens = 0
    /// Rolled-back attempts so far (diagnostics).
    private(set) var rollbacks = 0

    init(arena: JustArena, document: JustNodeRef, options: JustHTMLParseOptions = JustHTMLParseOptions()) {
        self.arena = arena
        self.document = document
        names = UnsafeMutablePointer<JustHTMLNameTable>.allocate(capacity: 1)
        names.initialize(to: JustHTMLNameTable(arena: arena))
        let tk = JustHTMLTokenizer(streamingSink: JustHTMLNameSink(t: names))
        builder = JustHTMLTreeBuilder(arena: arena, names: names, tk: tk, options: options)
        builder.beginDocument(document)
        builder.pausesAtScripts = true
        document.quirksMode = 0
    }

    deinit {
        close()
        buf.free()
        names.pointee.free()
        names.deinitialize(count: 1); names.deallocate()
    }

    var isFinished: Bool { finished }
    var isClosing: Bool { closing }
    /// Bytes received and not parsed yet.
    var pendingBytes: Int { buf.count - builder.tk.streamPos }

    // MARK: input

    func write(_ html: String, atInsertionPoint: Bool) {
        guard !finished, !closed, !closing || atInsertionPoint, !html.isEmpty else { return }
        var s = html
        s.withUTF8 { src in
            guard var p = src.baseAddress else { return }
            var c = src.count
            if atInsertionPoint, let ip = insertionPoints.last {
                insert(p, c, at: ip)
                return
            }
            if !sawNetworkInput {
                sawNetworkInput = true
                if c >= 3, p[0] == 0xEF, p[1] == 0xBB, p[2] == 0xBF { p += 3; c -= 3 }
            }
            if networkEndsWithCR, c > 0, p[0] == 0x0A { p += 1; c -= 1 }
            guard c > 0 else { return }
            networkEndsWithCR = p[c - 1] == 0x0D
            appendNormalised(p, c)
        }
    }

    func closeInput() { closing = true }

    func duringScript<T>(_ run: () throws -> T) rethrows -> T {
        insertionPoints.append(builder.tk.streamPos)
        defer { insertionPoints.removeLast() }
        return try run()
    }

    /// Appends `src` with CR LF / CR -> LF.
    private func appendNormalised(_ src: UnsafePointer<UInt8>, _ c: Int) {
        buf.ensure(c)
        if memchr(src, 0x0D, c) == nil { buf.append(src, c); return }
        var i = 0
        while i < c {
            let b = src[i]
            if b == 0x0D {
                buf.append(0x0A)
                if i + 1 < c, src[i + 1] == 0x0A { i += 1 }
            } else { buf.append(b) }
            i += 1
        }
    }

    /// Inserts normalised `src` at `at`; every insertion point at or after it moves past the new bytes.
    private func insert(_ src: UnsafePointer<UInt8>, _ c: Int, at: Int) {
        let oldCount = buf.count
        let tail = oldCount - at
        // Normalise into the end, then rotate it into place.
        appendNormalised(src, c)
        let added = buf.count - oldCount
        guard added > 0 else { return }
        if tail > 0 {
            let tmp = UnsafeMutablePointer<UInt8>.allocate(capacity: added)
            tmp.update(from: buf.p + oldCount, count: added)
            memmove(buf.p + at + added, buf.p + at, tail)
            (buf.p + at).update(from: tmp, count: added)
            tmp.deallocate()
        }
        for i in insertionPoints.indices where insertionPoints[i] >= at { insertionPoints[i] += added }
        if let s = stall, s.limit >= at { stall = nil }
    }

    // MARK: parsing

    func advance() -> Progress {
        if finished { return .finished }
        if closed { return .inputNeeded }
        compactIfLarge()
        defer { document.quirksMode = builder.quirks }
        while true {
            let limit = insertionPoints.last ?? buf.count
            let final = closing && insertionPoints.isEmpty
            if !final, let s = stall {
                if limit == s.limit { return .inputNeeded }
                if let need = s.need, limit > s.from,
                   memchr(buf.p + s.from, Int32(need), limit - s.from) == nil {
                    stall = Stall(limit: limit, from: max(s.from, limit - 16), need: need)
                    return .inputNeeded
                }
                stall = nil
            }
            builder.tk.streamSetInput(UnsafePointer(buf.p), count: limit)
            builder.prepareNextToken()
            let mark = builder.tk.streamMark()
            var k = builder.tk.next()
            if !final {
                switch decide(k, mark, limit) {
                case .accept: break
                case .wait(let need, let from):
                    builder.tk.streamRestore(mark)
                    rollbacks += 1
                    stall = Stall(limit: limit, from: from, need: need)
                    return .inputNeeded
                case .cut(let end):
                    builder.tk.streamRestore(mark)
                    builder.tk.streamSetInput(UnsafePointer(buf.p), count: end)
                    k = builder.tk.next()
                    builder.tk.streamSetInput(UnsafePointer(buf.p), count: limit)
                }
            }
            if k == .eof {
                // Only reached with `final`: everything before the network EOF is parsed.
                builder.attached.count = 0
                builder.dispatchEOF()
                finished = true
                close()
                return .finished
            }
            tokens += 1
            builder.processToken(k)
            if let script = builder.completedScript {
                builder.completedScript = nil
                return .script(JustNodeRef(script))
            }
        }
    }

    private enum Decision {
        case accept
        case wait(need: UInt8?, from: Int)
        case cut(Int)
    }

    /// Whether the token just produced from `buf[mark.pos..<limit]` is final (see INCREMENTAL TOKENIZING).
    private func decide(_ k: JustHTMLTokenKind, _ mark: JustHTMLTokenizer<JustHTMLNameSink>.StreamMark,
                        _ limit: Int) -> Decision {
        let start = mark.pos
        if k == .eof {
            // Nothing left, or a tag / comment / end tag the input ended inside (dropped at EOF; not at a limit).
            return .wait(need: start < limit ? 0x3E : nil, from: start)
        }
        if builder.tk.streamPos < limit { return .accept }
        let p = buf.p
        func endsWith(_ lit: StaticString) -> Bool {
            let l = lit.utf8CodeUnitCount
            guard limit - start >= l else { return false }
            return memcmp(p + limit - l, lit.utf8Start, l) == 0
        }
        func startsWith(_ lit: StaticString) -> Bool {
            let l = lit.utf8CodeUnitCount
            guard limit - start >= l else { return false }
            return memcmp(p + start, lit.utf8Start, l) == 0
        }
        switch k {
        case .startTag, .endTag:
            return .accept
        case .doctype:
            return p[limit - 1] == 0x3E ? .accept : .wait(need: 0x3E, from: limit)
        case .comment:
            if startsWith("<!--") {
                return endsWith("-->") || endsWith("--!>") ? .accept : .wait(need: 0x3E, from: limit)
            }
            return p[limit - 1] == 0x3E ? .accept : .wait(need: 0x3E, from: limit)
        case .text:
            break
        case .eof:
            return .accept
        }
        // Text that runs to the limit.
        switch mark.contentState {
        case .plaintext:
            return .accept
        case .scriptData:
            return .wait(need: 0x3C, from: max(start, limit - 16))
        case .data:
            if mark.pendingRawEnd { return .accept }
            if p[start] == 0x3C {
                if startsWith("<![CDATA[") {
                    return endsWith("]]>") ? .accept : .wait(need: 0x3E, from: limit)
                }
                return .wait(need: nil, from: limit)      // "<" or "</" at the limit: a tag may follow
            }
            return cutDecision(start, limit, entityCut(start, limit))
        case .rcdata:
            return cutDecision(start, limit, min(entityCut(start, limit), endTagCut(start, limit)))
        case .rawtext:
            return cutDecision(start, limit, endTagCut(start, limit))
        }
    }

    private func cutDecision(_ start: Int, _ limit: Int, _ cut: Int) -> Decision {
        if cut >= limit { return .accept }
        if cut <= start { return .wait(need: nil, from: limit) }
        return .cut(cut)
    }

    /// The offset of a character reference still open at the limit (`&`, `&name`, `&#digits`), else `limit`.
    private func entityCut(_ start: Int, _ limit: Int) -> Int {
        let p = buf.p
        var i = limit - 1
        while i >= start, Self.isAlnum(p[i]) { i -= 1 }
        if i >= start, p[i] == 0x23 { i -= 1 }
        if i >= start, p[i] == 0x26 { return i }
        return limit
    }

    /// The offset of a `<` near the limit that could still begin the appropriate end tag, else `limit`.
    private func endTagCut(_ start: Int, _ limit: Int) -> Int {
        let p = buf.p
        let window = builder.tk.streamLastTagCount + 3
        var i = limit - 1
        while i >= start, i >= limit - window {
            if p[i] == 0x3C { return i }
            i -= 1
        }
        return limit
    }

    @inline(__always) private static func isAlnum(_ b: UInt8) -> Bool {
        let l = b | 0x20
        return (l >= 0x61 && l <= 0x7A) || (b >= 0x30 && b <= 0x39)
    }

    /// Drops parsed input from the buffer front once it is large (between tokens).
    private func compactIfLarge() {
        let pos = builder.tk.streamPos
        guard pos >= 1 << 18, pos * 2 >= buf.count else { return }
        let rest = buf.count - pos
        if rest > 0 { memmove(buf.p, buf.p + pos, rest) }
        buf.count = rest
        builder.tk.streamShift(pos)
        for i in insertionPoints.indices { insertionPoints[i] -= pos }
        if var s = stall { s.limit -= pos; s.from = max(0, s.from - pos); stall = s }
    }

    /// Releases every node reference the builder holds (open elements, formatting list, head / form pointers).
    func close() {
        if closed { return }
        closed = true
        builder.completedScript = nil
        builder.finish()
    }
}
