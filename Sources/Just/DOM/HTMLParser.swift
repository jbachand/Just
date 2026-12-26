// HTMLParser.swift: the HTML Standard §13.2.6 tree construction stage (DOM-02), on the node arena (DOM-00)
// and the pull tokenizer (DOM-01).
//
// PUBLIC API (`JustHTMLParser`)
//   parse(arena:utf8:options:)         -> Document node (+1, the caller releases)
//   parse(arena:utf16:options:)        -> same, UTF-16 input (transcoded once by the tokenizer)
//   parse(arena:_ String:options:)     -> same (tests and host glue)
//   parseFragment(arena:utf8:context:options:)      innerHTML: `context` is the context element node (read only:
//                                      name, namespace, `encoding` attribute, form ancestor, document quirks mode)
//   parseFragment(arena:utf8:contextName:contextNS:options:)   same with a synthesized context
//     -> DocumentFragment (+1) owning the parsed top-level nodes, which belong to the context's document.
//   Options: `scriptingEnabled` (<noscript> is raw text), `allowDeclarativeShadowRoots` (document parse: true;
//   DOMParser: false; fragment parse: false unless setHTMLUnsafe-style callers pass true), `skipsLeadingBOM`
//   (document parse of the page's bytes: true; DOMParser: false; a fragment parse always keeps a leading U+FEFF).
//
// MODEL
//   * The stack of open elements and the list of active formatting elements each own +1 per entry; the tree
//     edge owns another, so an element removed from the tree while open (frameset, adoption agency) stays alive
//     until it leaves both lists. All lists are raw buffers (no ARC, no Swift Array on the token path).
//   * Element names are never Strings on the hot path: the tokenizer sink (`JustHTMLNameSink`) maps the lowercased
//     name bytes to a per-parse *local name id*; the id's table entry carries the engine atom, the closed-set tag
//     id (`JHT`, one byte), the SVG/MathML adjusted atoms and the foreign attribute namespace. All category tests
//     are bit masks indexed by `JHT`.
//   * Text is appended in place to the Text node before the insertion point; strings are Latin-1 `JustDOMStr`
//     unless a code unit needs 16 bits.
//   * <template> contents are a DocumentFragment in `ext.templateContent`; the appropriate-place algorithm
//     redirects there. A declarative <template shadowrootmode> is not inserted: the shadow root is attached to
//     the host straight away and *is* the template's contents, so the children parse into it.
//   * WebKit's DOM depth cap (maximumHTMLParserDOMTreeDepth = 512) is kept (JeffJS parity, measured on WKWebView).
//
// Known deliberate gaps (see the DOM-02 report): form owner association, template contents owner document,
// script "prepare" (DOM-09 reads `scriptAlreadyStarted`), shadow flag bit layout (`JustHTMLShadowFlags` is local
// until DOM-05 owns one), `JustDOMAtomSink.name(of:)` used once per fragment parse to classify the context element.

import Foundation

// MARK: - Options and shadow flags

nonisolated struct JustHTMLParseOptions {
    var scriptingEnabled = true
    var allowDeclarativeShadowRoots = true
    /// A leading U+FEFF is a byte order mark only in bytes being decoded (HTML §8.2.3.1 / Encoding "decode"); a
    /// parse of a string (DOMParser, innerHTML and the other fragment parses) keeps it as a character, as WebKit
    /// does. True for document parses (the page's own bytes); fragment parses never skip it.
    /// `JUST_HTML_STRING_BOM_LEGACY=1` = every parse skips it (old).
    var skipsLeadingBOM = true
    init(scriptingEnabled: Bool = true, allowDeclarativeShadowRoots: Bool = true, skipsLeadingBOM: Bool = true) {
        self.scriptingEnabled = scriptingEnabled
        self.allowDeclarativeShadowRoots = allowDeclarativeShadowRoots
        self.skipsLeadingBOM = skipsLeadingBOM
    }
    static let stringBOMLegacy = ProcessInfo.processInfo.environment["JUST_HTML_STRING_BOM_LEGACY"] == "1"
    /// Whether this parse drops a leading BOM (`fragment`: an innerHTML-style parse).
    func skipBOM(fragment: Bool) -> Bool { Self.stringBOMLegacy || (!fragment && skipsLeadingBOM) }
}

/// The parser writes `JustShadowFlag` bits (DOM/Shadow.swift) to `JustNodeExt.shadowFlags` for a declarative
/// shadow root, so `JustShadow.isOpen` etc. read them directly.
typealias JustHTMLShadowFlags = JustShadowFlag

/// Attribute namespace ids written to `JustDOMAttr.flags` for foreign (SVG/MathML) attributes. The attribute's name
/// atom is the qualified name ("xlink:href"); `xmlns` alone has no prefix.
nonisolated enum JustAttrNS {
    static let none: UInt32 = 0
    static let xlink: UInt32 = 1
    static let xml: UInt32 = 2
    static let xmlns: UInt32 = 3
}

// MARK: - Tag ids

/// The closed set of names the algorithm compares against. Case names are the lowercased tag names
/// (`var_` is `<var>`, `annotationxml` is `annotation-xml`).
nonisolated enum JHT: UInt8, CaseIterable {
    case unknown = 0
    case a, address, annotationxml, applet, area, article, aside, b, base, basefont, bgsound, big, blockquote, body, br
    case button, caption, center, code, col, colgroup, dd, desc, details, dialog, dir, div, dl, dt, em, embed
    case fieldset, figcaption, figure, font, footer, foreignobject, form, frame, frameset, h1, h2, h3, h4, h5, h6
    case head, header, hgroup, hr, html, i, iframe, image, img, input, keygen, li, link, listing, main, malignmark
    case marquee, math, menu, meta, mglyph, mi, mn, mo, ms, mtext, nav, nobr, noembed, noframes, noscript, object
    case ol, optgroup, option, p, param, plaintext, pre, rb, rp, rt, rtc, ruby, s, script, search, section, select
    case small, source, span, strike, strong, style, sub, summary, sup, svg, table, tbody, td, template, textarea
    case tfoot, th, thead, title, tr, track, tt, u, ul, var_, wbr, xmp

    var name: String {
        switch self {
        case .annotationxml: return "annotation-xml"
        case .var_: return "var"
        default: return String(describing: self)
        }
    }

    static let byName: [String: JHT] = {
        var d: [String: JHT] = [:]
        for t in JHT.allCases where t != .unknown { d[t.name] = t }
        return d
    }()
}

/// Category bits per `JHT` (HTML namespace meaning; foreign special/scope sets are in `JustHTMLCats.foreign*`).
nonisolated enum JC {
    static let special: UInt32 = 1 << 0
    static let formatting: UInt32 = 1 << 1
    static let scopeBound: UInt32 = 1 << 2      // default scope boundary (HTML)
    static let implied: UInt32 = 1 << 3         // generate implied end tags
    static let impliedAll: UInt32 = 1 << 4      // ... thoroughly
    static let heading: UInt32 = 1 << 5
    static let breakout: UInt32 = 1 << 6        // foreign content breakout start tags
    static let pCloser: UInt32 = 1 << 7         // address, article, ... (close a p, insert)
    static let blockEnd: UInt32 = 1 << 8        // address, ... (end tag: pop until)
    static let tableCtx: UInt32 = 1 << 9        // table, tbody, tfoot, thead, tr (foster targets)
    static let mathTextIP: UInt32 = 1 << 10     // mi mo mn ms mtext (MathML text integration point)
    static let inHeadStart: UInt32 = 1 << 11    // base basefont bgsound link meta noframes script style template title
    static let tableStart: UInt32 = 1 << 12     // caption col colgroup tbody td tfoot th thead tr
}

nonisolated enum JustHTMLCats {
    static let table: UnsafeMutablePointer<UInt32> = {
        let t = UnsafeMutablePointer<UInt32>.allocate(capacity: 256)
        t.initialize(repeating: 0, count: 256)
        func set(_ ts: [JHT], _ bit: UInt32) { for x in ts { t[Int(x.rawValue)] |= bit } }
        set([.address, .applet, .area, .article, .aside, .base, .basefont, .bgsound, .blockquote, .body, .br, .button,
             .caption, .center, .col, .colgroup, .dd, .details, .dir, .div, .dl, .dt, .embed, .fieldset, .figcaption,
             .figure, .footer, .form, .frame, .frameset, .h1, .h2, .h3, .h4, .h5, .h6, .head, .header, .hgroup, .hr,
             .html, .iframe, .img, .input, .keygen, .li, .link, .listing, .main, .marquee, .menu, .meta, .nav,
             .noembed, .noframes, .noscript, .object, .ol, .p, .param, .plaintext, .pre, .script, .search, .section,
             .select, .source, .style, .summary, .table, .tbody, .td, .template, .textarea, .tfoot, .th, .thead,
             .title, .tr, .track, .ul, .wbr, .xmp], JC.special)
        set([.a, .b, .big, .code, .em, .font, .i, .nobr, .s, .small, .strike, .strong, .tt, .u], JC.formatting)
        set([.applet, .caption, .html, .table, .td, .th, .marquee, .object, .template], JC.scopeBound)
        set([.dd, .dt, .li, .optgroup, .option, .p, .rb, .rp, .rt, .rtc], JC.implied)
        set([.caption, .colgroup, .dd, .dt, .li, .optgroup, .option, .p, .rb, .rp, .rt, .rtc, .tbody, .td, .tfoot,
             .th, .thead, .tr], JC.impliedAll)
        set([.h1, .h2, .h3, .h4, .h5, .h6], JC.heading)
        set([.b, .big, .blockquote, .body, .br, .center, .code, .dd, .div, .dl, .dt, .em, .embed, .h1, .h2, .h3, .h4,
             .h5, .h6, .head, .hr, .i, .img, .li, .listing, .menu, .meta, .nobr, .ol, .p, .pre, .ruby, .s, .small,
             .span, .strong, .strike, .sub, .sup, .table, .tt, .u, .ul, .var_], JC.breakout)
        set([.address, .article, .aside, .blockquote, .center, .details, .dialog, .dir, .div, .dl, .fieldset,
             .figcaption, .figure, .footer, .header, .hgroup, .main, .menu, .nav, .ol, .p, .search, .section,
             .summary, .ul], JC.pCloser)
        set([.address, .article, .aside, .blockquote, .button, .center, .details, .dialog, .dir, .div, .dl, .fieldset,
             .figcaption, .figure, .footer, .header, .hgroup, .listing, .main, .menu, .nav, .ol, .pre, .search,
             .section, .summary, .ul], JC.blockEnd)
        set([.table, .tbody, .tfoot, .thead, .tr], JC.tableCtx)
        set([.mi, .mo, .mn, .ms, .mtext], JC.mathTextIP)
        set([.base, .basefont, .bgsound, .link, .meta, .noframes, .script, .style, .template, .title], JC.inHeadStart)
        set([.caption, .col, .colgroup, .tbody, .td, .tfoot, .th, .thead, .tr], JC.tableStart)
        return t
    }()
}

// MARK: - Per-parse name table and tokenizer sink

nonisolated struct JustHTMLNameEntry {
    var hash: UInt32 = 0
    var atom: UInt32 = 0          // engine atom of the (lowercased) name
    var svgAtom: UInt32 = 0       // SVG-adjusted tag name atom (== atom when no adjustment)
    var svgAttr: UInt32 = 0       // SVG-adjusted attribute name atom
    var mathAttr: UInt32 = 0      // MathML-adjusted attribute name atom (definitionURL)
    var off: Int32 = 0
    var len: Int32 = 0
    var tid: JHT = .unknown
    var attrNS: UInt8 = 0         // JustAttrNS id of a foreign attribute (xlink:href ...), 0 none
    var attrKind: UInt8 = 0       // see JHA
    var svgMixed = false          // svgAtom has an upper-case letter
}

/// Attribute kinds the tree builder inspects.
nonisolated enum JHA {
    static let type: UInt8 = 1, encoding: UInt8 = 2, color: UInt8 = 3, face: UInt8 = 4, size: UInt8 = 5
    static let shadowMode: UInt8 = 6, shadowDelegates: UInt8 = 7, shadowClonable: UInt8 = 8, shadowSerializable: UInt8 = 9
}

nonisolated enum JustHTMLAdjust {
    static let svgTags: [String: String] = [
        "altglyph": "altGlyph", "altglyphdef": "altGlyphDef", "altglyphitem": "altGlyphItem",
        "animatecolor": "animateColor", "animatemotion": "animateMotion", "animatetransform": "animateTransform",
        "clippath": "clipPath", "feblend": "feBlend", "fecolormatrix": "feColorMatrix",
        "fecomponenttransfer": "feComponentTransfer", "fecomposite": "feComposite",
        "feconvolvematrix": "feConvolveMatrix", "fediffuselighting": "feDiffuseLighting",
        "fedisplacementmap": "feDisplacementMap", "fedistantlight": "feDistantLight", "fedropshadow": "feDropShadow",
        "feflood": "feFlood", "fefunca": "feFuncA", "fefuncb": "feFuncB", "fefuncg": "feFuncG", "fefuncr": "feFuncR",
        "fegaussianblur": "feGaussianBlur", "feimage": "feImage", "femerge": "feMerge", "femergenode": "feMergeNode",
        "femorphology": "feMorphology", "feoffset": "feOffset", "fepointlight": "fePointLight",
        "fespecularlighting": "feSpecularLighting", "fespotlight": "feSpotLight", "fetile": "feTile",
        "feturbulence": "feTurbulence", "foreignobject": "foreignObject", "glyphref": "glyphRef",
        "lineargradient": "linearGradient", "radialgradient": "radialGradient", "textpath": "textPath",
    ]
    static let svgAttrs: [String: String] = [
        "attributename": "attributeName", "attributetype": "attributeType", "basefrequency": "baseFrequency",
        "baseprofile": "baseProfile", "calcmode": "calcMode", "clippathunits": "clipPathUnits",
        "diffuseconstant": "diffuseConstant", "edgemode": "edgeMode", "filterunits": "filterUnits",
        "glyphref": "glyphRef", "gradienttransform": "gradientTransform", "gradientunits": "gradientUnits",
        "kernelmatrix": "kernelMatrix", "kernelunitlength": "kernelUnitLength", "keypoints": "keyPoints",
        "keysplines": "keySplines", "keytimes": "keyTimes", "lengthadjust": "lengthAdjust",
        "limitingconeangle": "limitingConeAngle", "markerheight": "markerHeight", "markerunits": "markerUnits",
        "markerwidth": "markerWidth", "maskcontentunits": "maskContentUnits", "maskunits": "maskUnits",
        "numoctaves": "numOctaves", "pathlength": "pathLength", "patterncontentunits": "patternContentUnits",
        "patterntransform": "patternTransform", "patternunits": "patternUnits", "pointsatx": "pointsAtX",
        "pointsaty": "pointsAtY", "pointsatz": "pointsAtZ", "preservealpha": "preserveAlpha",
        "preserveaspectratio": "preserveAspectRatio", "primitiveunits": "primitiveUnits", "refx": "refX",
        "refy": "refY", "repeatcount": "repeatCount", "repeatdur": "repeatDur",
        "requiredextensions": "requiredExtensions", "requiredfeatures": "requiredFeatures",
        "specularconstant": "specularConstant", "specularexponent": "specularExponent",
        "spreadmethod": "spreadMethod", "startoffset": "startOffset", "stddeviation": "stdDeviation",
        "stitchtiles": "stitchTiles", "surfacescale": "surfaceScale", "systemlanguage": "systemLanguage",
        "tablevalues": "tableValues", "targetx": "targetX", "targety": "targetY", "textlength": "textLength",
        "viewbox": "viewBox", "viewtarget": "viewTarget", "xchannelselector": "xChannelSelector",
        "ychannelselector": "yChannelSelector", "zoomandpan": "zoomAndPan",
    ]
    static let foreignNS: [String: UInt8] = [
        "xlink:actuate": 1, "xlink:arcrole": 1, "xlink:href": 1, "xlink:role": 1, "xlink:show": 1,
        "xlink:title": 1, "xlink:type": 1, "xml:lang": 2, "xml:space": 2, "xmlns": 3, "xmlns:xlink": 3,
    ]
    static let attrKinds: [String: UInt8] = [
        "type": JHA.type, "encoding": JHA.encoding, "color": JHA.color, "face": JHA.face, "size": JHA.size,
        "shadowrootmode": JHA.shadowMode, "shadowrootdelegatesfocus": JHA.shadowDelegates,
        "shadowrootclonable": JHA.shadowClonable, "shadowrootserializable": JHA.shadowSerializable,
    ]
}

nonisolated struct JustHTMLNameTable {
    var entries: UnsafeMutablePointer<JustHTMLNameEntry>
    var count = 1
    var cap = 256
    var slots: UnsafeMutablePointer<UInt32>
    var slotCap = 1024
    var buf: UnsafeMutablePointer<UInt8>
    var bufCount = 0
    var bufCap = 8192
    let arena: JustArena

    init(arena: JustArena) {
        self.arena = arena
        entries = UnsafeMutablePointer<JustHTMLNameEntry>.allocate(capacity: 256)
        entries.initialize(repeating: JustHTMLNameEntry(), count: 256)
        slots = UnsafeMutablePointer<UInt32>.allocate(capacity: 1024)
        slots.initialize(repeating: 0, count: 1024)
        buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 8192)
    }

    func free() { entries.deallocate(); slots.deallocate(); buf.deallocate() }

    /// Local id (>= 1) of the name bytes (already ASCII-lowercased by the tokenizer).
    mutating func id(_ p: UnsafePointer<UInt8>, _ n: Int) -> UInt32 {
        var h: UInt32 = 2166136261
        for i in 0..<n { h = (h ^ UInt32(p[i])) &* 16777619 }
        var i = Int(h) & (slotCap - 1)
        while true {
            let e = slots[i]
            if e == 0 { break }
            let en = entries[Int(e)]
            if en.hash == h && Int(en.len) == n && memcmp(buf + Int(en.off), p, n) == 0 { return e }
            i = (i + 1) & (slotCap - 1)
        }
        return insertNew(p, n, h, slot: i)
    }

    @inline(never)
    private mutating func insertNew(_ p: UnsafePointer<UInt8>, _ n: Int, _ h: UInt32, slot: Int) -> UInt32 {
        if count == cap {
            let ne = UnsafeMutablePointer<JustHTMLNameEntry>.allocate(capacity: cap * 2)
            ne.initialize(repeating: JustHTMLNameEntry(), count: cap * 2)
            ne.update(from: entries, count: count)
            entries.deallocate(); entries = ne; cap *= 2
        }
        if bufCount + n > bufCap {
            var nc = bufCap * 2
            while nc < bufCount + n { nc *= 2 }
            let nb = UnsafeMutablePointer<UInt8>.allocate(capacity: nc)
            nb.update(from: buf, count: bufCount)
            buf.deallocate(); buf = nb; bufCap = nc
        }
        let id = count
        count += 1
        (buf + bufCount).update(from: p, count: n)
        var e = JustHTMLNameEntry()
        e.hash = h; e.off = Int32(bufCount); e.len = Int32(n)
        bufCount += n
        let s = String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self)
        func atom(_ x: String) -> UInt32 { arena.atom(x) }
        e.atom = atom(s)
        e.tid = JHT.byName[s] ?? .unknown
        if let t = JustHTMLAdjust.svgTags[s] { e.svgAtom = atom(t); e.svgMixed = true } else { e.svgAtom = e.atom }
        if let t = JustHTMLAdjust.svgAttrs[s] { e.svgAttr = atom(t) } else { e.svgAttr = e.atom }
        e.mathAttr = s == "definitionurl" ? atom("definitionURL") : e.atom
        e.attrNS = JustHTMLAdjust.foreignNS[s] ?? 0
        e.attrKind = JustHTMLAdjust.attrKinds[s] ?? 0
        entries[id] = e
        slots[slot] = UInt32(id)
        if count * 2 > slotCap {
            let nc = slotCap * 2
            let ns = UnsafeMutablePointer<UInt32>.allocate(capacity: nc)
            ns.initialize(repeating: 0, count: nc)
            for k in 1..<count {
                var j = Int(entries[k].hash) & (nc - 1)
                while ns[j] != 0 { j = (j + 1) & (nc - 1) }
                ns[j] = UInt32(k)
            }
            slots.deallocate(); slots = ns; slotCap = nc
        }
        return UInt32(id)
    }

    @inline(__always) func bytes(_ id: UInt32) -> UnsafeBufferPointer<UInt8> {
        let e = entries[Int(id)]
        return UnsafeBufferPointer(start: buf + Int(e.off), count: Int(e.len))
    }
}

nonisolated struct JustHTMLNameSink: JustHTMLAtomSink {
    let t: UnsafeMutablePointer<JustHTMLNameTable>
    @inline(__always) mutating func atom(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> UInt32 {
        t.pointee.id(bytes, count)
    }
}

// MARK: - Small raw buffers

nonisolated struct JHBuf<T> {
    var p: UnsafeMutablePointer<T>
    var count = 0
    var cap: Int
    init(cap: Int) { self.cap = cap; p = UnsafeMutablePointer<T>.allocate(capacity: cap) }
    func free() { p.deallocate() }
    @inline(__always) mutating func push(_ v: T) {
        if count == cap { grow() }
        (p + count).initialize(to: v)
        count += 1
    }
    @inline(never) mutating func grow() {
        let np = UnsafeMutablePointer<T>.allocate(capacity: cap * 2)
        np.moveInitialize(from: p, count: count)
        p.deallocate(); p = np; cap *= 2
    }
    mutating func insert(_ v: T, at i: Int) {
        if count == cap { grow() }
        if i < count { (p + i + 1).moveInitialize(from: p + i, count: count - i) }
        (p + i).initialize(to: v)
        count += 1
    }
    mutating func remove(at i: Int) {
        if i + 1 < count { (p + i).moveInitialize(from: p + i + 1, count: count - i - 1) }
        count -= 1
    }
    @inline(__always) subscript(i: Int) -> T {
        get { p[i] }
        nonmutating set { p[i] = newValue }
    }
}

/// Stack-of-open-elements entry. The stack owns +1 on `p`.
nonisolated struct JHSE {
    var p: JustNodePtr
    var lname: UInt32        // local id of the lowercased local name
    var tid: JHT
    var ns: UInt8
    var fl: UInt8            // 1: HTML integration point (annotation-xml with encoding text/html | application/xhtml+xml)
}

/// Active-formatting entry; `p == nil` is a marker. The list owns +1 on `p`.
nonisolated struct JHAFE {
    var p: JustNodePtr?
    var tid: JHT
}

nonisolated enum JHMode: UInt8 {
    case initial, beforeHTML, beforeHead, inHead, inHeadNoscript, afterHead
    case inBody, text, inTable, inTableText, inCaption, inColumnGroup
    case inTableBody, inRow, inCell, inSelect, inSelectInTable, inTemplate
    case afterBody, inFrameset, afterFrameset, afterAfterBody, afterAfterFrameset
}

/// The token being processed (a view of the tokenizer's reused record, or a synthesized one).
nonisolated struct JHTok {
    var kind: JustHTMLTokenKind
    var name: UInt32 = 0
    var tid: JHT = .unknown
    var attrs = false           // the tokenizer's attribute list belongs to this token
    var selfClosing = false
    var text = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
}

nonisolated struct JHPlace {
    var parent: JustNodePtr
    var before: JustNodePtr?
    var fostered: Bool
}

nonisolated enum JHScope { case regular, listItem, button, table, select }

// MARK: - Public entry points

nonisolated enum JustHTMLParser {

    static func parse(arena: JustArena, utf8: UnsafeBufferPointer<UInt8>,
                      options: JustHTMLParseOptions = JustHTMLParseOptions()) -> JustNodeRef {
        let names = UnsafeMutablePointer<JustHTMLNameTable>.allocate(capacity: 1)
        names.initialize(to: JustHTMLNameTable(arena: arena))
        let tk = JustHTMLTokenizer(utf8: utf8, sink: JustHTMLNameSink(t: names), skipBOM: options.skipBOM(fragment: false))
        return runDocument(arena, names, tk, options)
    }

    static func parse(arena: JustArena, utf16: UnsafeBufferPointer<UInt16>,
                      options: JustHTMLParseOptions = JustHTMLParseOptions()) -> JustNodeRef {
        let names = UnsafeMutablePointer<JustHTMLNameTable>.allocate(capacity: 1)
        names.initialize(to: JustHTMLNameTable(arena: arena))
        let tk = JustHTMLTokenizer(utf16: utf16, sink: JustHTMLNameSink(t: names), skipBOM: options.skipBOM(fragment: false))
        return runDocument(arena, names, tk, options)
    }

    static func parse(arena: JustArena, _ html: String, options: JustHTMLParseOptions = JustHTMLParseOptions()) -> JustNodeRef {
        var s = html
        return s.withUTF8 { parse(arena: arena, utf8: $0, options: options) }
    }

    private static func runDocument(_ arena: JustArena, _ names: UnsafeMutablePointer<JustHTMLNameTable>,
                                    _ tk: consuming JustHTMLTokenizer<JustHTMLNameSink>,
                                    _ options: JustHTMLParseOptions) -> JustNodeRef {
        let doc = arena.createDocument()
        var b = JustHTMLTreeBuilder(arena: arena, names: names, tk: tk, options: options)
        b.beginDocument(doc)
        b.run()
        b.finish()
        names.pointee.free()
        names.deinitialize(count: 1); names.deallocate()
        return doc
    }

    /// innerHTML-style fragment parse with a real context element (read only).
    static func parseFragment(arena: JustArena, utf8: UnsafeBufferPointer<UInt8>, context: JustNodeRef,
                              options: JustHTMLParseOptions = JustHTMLParseOptions(scriptingEnabled: true,
                                                                                  allowDeclarativeShadowRoots: false)) -> JustNodeRef {
        let names = UnsafeMutablePointer<JustHTMLNameTable>.allocate(capacity: 1)
        names.initialize(to: JustHTMLNameTable(arena: arena))
        let tk = JustHTMLTokenizer(utf8: utf8, sink: JustHTMLNameSink(t: names), skipBOM: options.skipBOM(fragment: true))
        var b = JustHTMLTreeBuilder(arena: arena, names: names, tk: tk, options: options)
        let frag = b.beginFragment(context: context)
        b.run()
        b.finish()
        names.pointee.free()
        names.deinitialize(count: 1); names.deallocate()
        return frag
    }

    static func parseFragment(arena: JustArena, _ html: String, context: JustNodeRef,
                              options: JustHTMLParseOptions = JustHTMLParseOptions(scriptingEnabled: true,
                                                                                  allowDeclarativeShadowRoots: false)) -> JustNodeRef {
        var s = html
        return s.withUTF8 { parseFragment(arena: arena, utf8: $0, context: context, options: options) }
    }

    /// Synthesizes the context element (`contextName` is the local name, case preserved for foreign contexts).
    static func parseFragment(arena: JustArena, _ html: String, contextName: String, contextNS: UInt8 = JustNS.html,
                              options: JustHTMLParseOptions = JustHTMLParseOptions(scriptingEnabled: true,
                                                                                  allowDeclarativeShadowRoots: false)) -> JustNodeRef {
        let lower = contextNS == JustNS.html ? contextName.lowercased() : contextName
        let ctx = arena.createElement(tag: arena.atom(lower), ns: contextNS,
                                      mixedCase: contextNS != JustNS.html && lower != lower.lowercased())
        let f = parseFragment(arena: arena, html, context: ctx, options: options)
        ctx.release()
        return f
    }
}

// MARK: - The tree builder

nonisolated struct JustHTMLTreeBuilder: ~Copyable {
    var tk: JustHTMLTokenizer<JustHTMLNameSink>
    let names: UnsafeMutablePointer<JustHTMLNameTable>
    let arena: JustArena
    let scripting: Bool
    let allowDSD: Bool

    var ownerDoc: JustNodeRef?          // owner document for created nodes (nil: none)
    var docNode: JustNodeRef?           // the Document being built (document parse)
    var rootParent: JustNodePtr         // Document, or the fragment parse's root <html>
    var rootHolder: JustNodePtr?        // fragment parse: the owned root <html> element

    var stack = JHBuf<JHSE>(cap: 64)
    var afe = JHBuf<JHAFE>(cap: 16)
    var templateModes = JHBuf<UInt8>(cap: 8)
    var attached = JHBuf<JustNodePtr>(cap: 16)
    var mode = JHMode.initial
    var originalMode = JHMode.initial
    var headEl: JustNodePtr?            // owned +1
    var formEl: JustNodePtr?            // owned +1
    var framesetOK = true
    var foster = false
    var ignoreLF = false
    var fragment = false
    var ctx: JHSE?
    var quirks: UInt8 = 0
    var reachedMaxDepth = false
    var pending = JustHTMLByteBuf(capacity: 256)
    var pendingWSOnly = true
    var scratch = JustHTMLByteBuf(capacity: 256)
    var u16: UnsafeMutablePointer<UInt16>
    var u16cap = 256
    let lidCache: UnsafeMutablePointer<UInt32>   // JHT -> local id, 0 = not interned yet
    static let maxDepth = 512
    /// Streaming parse: an HTML `</script>` in the text insertion mode records its element here (the stream parser
    /// hands it to the embedder, which runs the script before parsing on).
    var pausesAtScripts = false
    var completedScript: JustNodePtr?

    init(arena: JustArena, names: UnsafeMutablePointer<JustHTMLNameTable>, tk: consuming JustHTMLTokenizer<JustHTMLNameSink>,
         options: JustHTMLParseOptions) {
        self.arena = arena
        self.names = names
        self.tk = tk
        scripting = options.scriptingEnabled
        allowDSD = options.allowDeclarativeShadowRoots
        rootParent = UnsafeMutablePointer<JustNode>(bitPattern: 8)!   // replaced by begin*
        u16 = UnsafeMutablePointer<UInt16>.allocate(capacity: 256)
        lidCache = UnsafeMutablePointer<UInt32>.allocate(capacity: 256)
        lidCache.initialize(repeating: 0, count: 256)
    }

    deinit {
        stack.free(); afe.free(); templateModes.free(); attached.free(); pending.free(); scratch.free()
        u16.deallocate(); lidCache.deallocate()
    }

    // MARK: setup / teardown

    mutating func beginDocument(_ doc: JustNodeRef) {
        docNode = doc
        ownerDoc = doc
        rootParent = doc.p
    }

    /// Returns the (empty until `run`) result fragment; its children are moved in by `finish`.
    mutating func beginFragment(context: JustNodeRef) -> JustNodeRef {
        fragment = true
        ownerDoc = context.ownerDocument
        quirks = ownerDoc?.quirksMode ?? 0
        let htmlID = lid(.html)
        let root = arena.createElement(tag: names.pointee.entries[Int(htmlID)].atom, ownerDocument: ownerDoc)
        rootHolder = root.p
        rootParent = root.p
        stack.push(JHSE(p: root.p, lname: htmlID, tid: .html, ns: JustNS.html, fl: 0))
        arena.retain(root.p)          // the stack's +1 (the +1 from create stays in rootHolder)

        // Classify the context element.
        let isHTML = context.ns == JustNS.html
        var cname = ""
        if let n = arena.sink.name(of: context.tag) { cname = n }
        if isHTML { cname = cname.lowercased() }
        let lowerName = Array(cname.lowercased().utf8)
        let cid = lowerName.withUnsafeBufferPointer { names.pointee.id($0.baseAddress ?? UnsafePointer(bitPattern: 1)!, $0.count) }
        let tid = names.pointee.entries[Int(cid)].tid
        var fl: UInt8 = 0
        if context.ns == JustNS.mathml, tid == .annotationxml {
            let enc = arena.atom("encoding")
            if let v = context.attribute(enc) {
                let s = v.toString().lowercased()
                if s == "text/html" || s == "application/xhtml+xml" { fl = 1 }
            }
        }
        let cse = JHSE(p: context.p, lname: cid, tid: tid, ns: context.ns, fl: fl)
        ctx = cse

        if isHTML {
            switch tid {
            case .title, .textarea: tk.contentState = .rcdata
            case .style, .xmp, .iframe, .noembed, .noframes: tk.contentState = .rawtext
            case .script: tk.contentState = .scriptData
            case .noscript: if scripting { tk.contentState = .rawtext }
            case .plaintext: tk.contentState = .plaintext
            default: break
            }
            if tid == .template { templateModes.push(JHMode.inTemplate.rawValue) }
        }
        resetInsertionMode()
        // Form pointer: nearest form ancestor of the context (inclusive).
        let formAtom = arena.atom("form")
        var c: JustNodeRef? = context
        while let n = c {
            if n.isElement && n.ns == JustNS.html && n.tag == formAtom { formEl = n.p; arena.retain(n.p); break }
            c = n.parent
        }

        let frag = arena.createFragment(ownerDocument: ownerDoc)
        fragResult = frag
        return frag
    }
    var fragResult: JustNodeRef? = nil
    var selectAtom: UInt32 = 0, optionAtom: UInt32 = 0, selectedAtom: UInt32 = 0, selectedContentAtom: UInt32 = 0

    /// Fragment: move the root's children into the result. Always: drop every reference the builder owns.
    mutating func finish() {
        while stack.count > 0 { popCurrent() }
        while afe.count > 0 { if let p = afe[afe.count - 1].p { arena.release(p) }; afe.count -= 1 }
        if let h = headEl { arena.release(h); headEl = nil }
        if let f = formEl { arena.release(f); formEl = nil }
        if let root = rootHolder, let frag = fragResult {
            while let c = root.pointee.firstChild { _ = arena.appendChild(frag, JustNodeRef(c)) }
            arena.release(root)
            rootHolder = nil
        }
        if let d = docNode { d.quirksMode = quirks }
    }

    // MARK: main loop

    mutating func run() {
        while true {
            prepareNextToken()
            let k = tk.next()
            if k == .eof {
                attached.count = 0
                dispatchEOF()
                return
            }
            processToken(k)
        }
    }

    /// Before each `tk.next()`: the tokenizer's CDATA rule follows the adjusted current node.
    @inline(__always) mutating func prepareNextToken() {
        if let a = adjustedCurrent { tk.allowCDATA = a.ns != JustNS.html } else { tk.allowCDATA = false }
    }

    /// Tree construction for the token `tk.next()` just produced (`k` is not `.eof`). The streaming parser
    /// (DOM/HTMLStreamParser.swift) calls this for each token it accepts.
    mutating func processToken(_ k: JustHTMLTokenKind) {
            attached.count = 0
            switch k {
            case .eof:
                dispatchEOF()
                return
            case .text:
                var t = JHTok(kind: .text)
                t.text = tk.bytes(tk.token.data)
                if ignoreLF {
                    ignoreLF = false
                    if t.text.count > 0 && t.text[0] == 0x0A {
                        t.text = UnsafeBufferPointer(rebasing: t.text[1...])
                        if t.text.count == 0 { return }
                    }
                }
                dispatch(t)
            case .comment:
                ignoreLF = false
                var t = JHTok(kind: .comment)
                t.text = tk.bytes(tk.token.data)
                dispatch(t)
            case .doctype:
                ignoreLF = false
                dispatch(JHTok(kind: .doctype))
            case .startTag, .endTag:
                ignoreLF = false
                let id = tk.token.nameAtom
                var t = JHTok(kind: k)
                t.name = id
                t.tid = names.pointee.entries[Int(id)].tid
                t.attrs = k == .startTag && tk.token.attrCount > 0
                t.selfClosing = tk.token.selfClosing
                dispatch(t)
            }
    }

    // MARK: ids and atoms

    mutating func lid(_ t: JHT) -> UInt32 {
        let c = lidCache[Int(t.rawValue)]
        if c != 0 { return c }
        var s = t.name
        let id = s.withUTF8 { names.pointee.id($0.baseAddress!, $0.count) }
        lidCache[Int(t.rawValue)] = id
        return id
    }

    @inline(__always) func cat(_ t: JHT) -> UInt32 { JustHTMLCats.table[Int(t.rawValue)] }
    @inline(__always) func ent(_ id: UInt32) -> JustHTMLNameEntry { names.pointee.entries[Int(id)] }

    // MARK: stack helpers

    @inline(__always) var cur: JHSE { stack.p[stack.count - 1] }
    @inline(__always) var hasCur: Bool { stack.count > 0 }
    @inline(__always) func isH(_ e: JHSE, _ t: JHT) -> Bool { e.ns == JustNS.html && e.tid == t }
    @inline(__always) func curIs(_ t: JHT) -> Bool { stack.count > 0 && isH(cur, t) }
    @inline(__always) func curCat(_ m: UInt32) -> Bool { stack.count > 0 && cur.ns == JustNS.html && cat(cur.tid) & m != 0 }

    var adjustedCurrent: JHSE? {
        if fragment && stack.count == 1 { return ctx }
        return stack.count > 0 ? cur : nil
    }

    mutating func popCurrent() {
        let e = stack.p[stack.count - 1]
        stack.count -= 1
        if e.tid == .option && e.ns == JustNS.html { maybeCloneOption(e.p) }
        arena.release(e.p)
    }

    /// Customizable select: a popped option that is its select's selected option is cloned into the select's
    /// `<selectedcontent>` (last `selected` option, else the first).
    mutating func maybeCloneOption(_ optP: JustNodePtr) {
        if selectAtom == 0 {
            selectAtom = arena.atom("select"); optionAtom = arena.atom("option")
            selectedAtom = arena.atom("selected"); selectedContentAtom = arena.atom("selectedcontent")
        }
        let opt = JustNodeRef(optP)
        var a = opt.parent
        while let x = a, !(x.isElement && x.ns == JustNS.html && x.tag == selectAtom) { a = x.parent }
        guard let sel = a else { return }
        var firstOpt: JustNodeRef? = nil, lastSelected: JustNodeRef? = nil, content: JustNodeRef? = nil
        // preorder walk
        var node: JustNodeRef? = sel.firstChild
        while let n = node {
            if n.isElement && n.ns == JustNS.html {
                if n.tag == optionAtom {
                    if firstOpt == nil { firstOpt = n }
                    if n.attribute(selectedAtom) != nil { lastSelected = n }
                } else if n.tag == selectedContentAtom && content == nil { content = n }
            }
            if let c = n.firstChild { node = c; continue }
            var cur: JustNodeRef = n
            node = nil
            while cur.p != sel.p {
                if let s2 = cur.nextSibling { node = s2; break }
                guard let up = cur.parent else { break }
                cur = up
            }
            if node == nil { break }
        }
        guard let target = lastSelected ?? firstOpt, target.p == optP, let sc = content else { return }
        while let c = sc.firstChild { arena.remove(c) }
        var kid = opt.firstChild
        while let k = kid {
            let cl = deepClone(k)
            _ = arena.appendChild(sc, cl)
            cl.release()
            kid = k.nextSibling
        }
    }

    mutating func deepClone(_ n: JustNodeRef) -> JustNodeRef {
        if n.isElement {
            let c = cloneElement(n.p, tid: .unknown)
            var k = n.firstChild
            while let x = k {
                let cc = deepClone(x)
                _ = arena.appendChild(c, cc)
                cc.release()
                k = x.nextSibling
            }
            return c
        }
        let d = n.data!.retain()
        return arena.createCharacterData(type: n.type, data: d, ownerDocument: ownerDoc)
    }

    mutating func popUntil(_ t: JHT) {
        while stack.count > 0 {
            let e = cur
            popCurrent()
            if isH(e, t) { return }
        }
    }

    mutating func popUntilCat(_ m: UInt32) {
        while stack.count > 0 {
            let e = cur
            popCurrent()
            if e.ns == JustNS.html && cat(e.tid) & m != 0 { return }
        }
    }

    func stackIndex(of p: JustNodePtr) -> Int? {
        var i = stack.count - 1
        while i >= 0 { if stack.p[i].p == p { return i }; i -= 1 }
        return nil
    }

    mutating func removeFromStack(at i: Int) {
        let e = stack.p[i]
        stack.remove(at: i)
        arena.release(e.p)
    }

    func isSpecial(_ e: JHSE) -> Bool {
        switch e.ns {
        case JustNS.html: return cat(e.tid) & JC.special != 0
        case JustNS.mathml: return cat(e.tid) & JC.mathTextIP != 0 || e.tid == .annotationxml
        case JustNS.svg: return e.tid == .foreignobject || e.tid == .desc || e.tid == .title
        default: return false
        }
    }

    func isScopeBoundary(_ e: JHSE) -> Bool {
        switch e.ns {
        case JustNS.html: return cat(e.tid) & JC.scopeBound != 0
        case JustNS.mathml: return cat(e.tid) & JC.mathTextIP != 0 || e.tid == .annotationxml
        case JustNS.svg: return e.tid == .foreignobject || e.tid == .desc || e.tid == .title
        default: return false
        }
    }

    func hasInScope(_ t: JHT, _ s: JHScope = .regular) -> Bool {
        var i = stack.count - 1
        while i >= 0 {
            let e = stack.p[i]
            if e.ns == JustNS.html && e.tid == t { return true }
            switch s {
            case .regular: if isScopeBoundary(e) { return false }
            case .listItem:
                if isScopeBoundary(e) || (e.ns == JustNS.html && (e.tid == .ol || e.tid == .ul)) { return false }
            case .button:
                if isScopeBoundary(e) || (e.ns == JustNS.html && e.tid == .button) { return false }
            case .table:
                if e.ns == JustNS.html && (e.tid == .html || e.tid == .table || e.tid == .template) { return false }
            case .select:
                if !(e.ns == JustNS.html && (e.tid == .optgroup || e.tid == .option)) { return false }
            }
            i -= 1
        }
        return false
    }

    func hasInTableScope(_ a: JHT, _ b: JHT = .unknown, _ c: JHT = .unknown) -> Bool {
        var i = stack.count - 1
        while i >= 0 {
            let e = stack.p[i]
            if e.ns == JustNS.html {
                if e.tid != .unknown && (e.tid == a || e.tid == b || e.tid == c) { return true }
                if e.tid == .html || e.tid == .table || e.tid == .template { return false }
            }
            i -= 1
        }
        return false
    }

    func hasNodeInScope(_ p: JustNodePtr) -> Bool {
        var i = stack.count - 1
        while i >= 0 {
            let e = stack.p[i]
            if e.p == p { return true }
            if isScopeBoundary(e) { return false }
            i -= 1
        }
        return false
    }

    func hasHeadingInScope() -> Bool {
        var i = stack.count - 1
        while i >= 0 {
            let e = stack.p[i]
            if e.ns == JustNS.html && cat(e.tid) & JC.heading != 0 { return true }
            if isScopeBoundary(e) { return false }
            i -= 1
        }
        return false
    }

    var templateOnStack: Bool {
        var i = stack.count - 1
        while i >= 0 { if isH(stack.p[i], .template) { return true }; i -= 1 }
        return false
    }

    mutating func generateImpliedEndTags(except: JHT = .unknown) {
        while curCat(JC.implied) && cur.tid != except { popCurrent() }
    }

    mutating func generateImpliedEndTagsThoroughly() {
        while curCat(JC.impliedAll) { popCurrent() }
    }

    mutating func closePElement() {
        generateImpliedEndTags(except: .p)
        popUntil(.p)
    }

    mutating func closePIfInButtonScope() {
        if hasInScope(.p, .button) { closePElement() }
    }

    // MARK: strings

    func isASCII(_ b: UnsafeBufferPointer<UInt8>) -> Bool {
        var i = 0
        let n = b.count
        guard let base = b.baseAddress else { return true }
        while i + 8 <= n {
            var w: UInt64 = 0
            memcpy(&w, base + i, 8)
            if w & 0x8080_8080_8080_8080 != 0 { return false }
            i += 8
        }
        while i < n { if base[i] >= 0x80 { return false }; i += 1 }
        return true
    }

    /// Decodes UTF-8 (lenient: bad bytes become U+FFFD) into `u16`; returns the unit count.
    mutating func decode(_ b: UnsafeBufferPointer<UInt8>) -> Int {
        if b.count > u16cap {
            u16.deallocate()
            u16cap = max(b.count, u16cap * 2)
            u16 = UnsafeMutablePointer<UInt16>.allocate(capacity: u16cap)
        }
        var o = 0
        var i = 0
        let n = b.count
        while i < n {
            let c = b[i]
            if c < 0x80 { u16[o] = UInt16(c); o += 1; i += 1; continue }
            var cp: UInt32 = 0xFFFD
            var len = 1
            if c >= 0xC2 && c <= 0xDF, i + 1 < n, b[i + 1] & 0xC0 == 0x80 {
                cp = UInt32(c & 0x1F) << 6 | UInt32(b[i + 1] & 0x3F); len = 2
            } else if c >= 0xE0 && c <= 0xEF, i + 2 < n, b[i + 1] & 0xC0 == 0x80, b[i + 2] & 0xC0 == 0x80 {
                let v = UInt32(c & 0x0F) << 12 | UInt32(b[i + 1] & 0x3F) << 6 | UInt32(b[i + 2] & 0x3F)
                if v >= 0x800 && !(v >= 0xD800 && v <= 0xDFFF) { cp = v; len = 3 }
            } else if c >= 0xF0 && c <= 0xF4, i + 3 < n, b[i + 1] & 0xC0 == 0x80, b[i + 2] & 0xC0 == 0x80, b[i + 3] & 0xC0 == 0x80 {
                let v = UInt32(c & 0x07) << 18 | UInt32(b[i + 1] & 0x3F) << 12 | UInt32(b[i + 2] & 0x3F) << 6 | UInt32(b[i + 3] & 0x3F)
                if v >= 0x10000 && v <= 0x10FFFF { cp = v; len = 4 }
            }
            if cp >= 0x10000 {
                let v = cp - 0x10000
                u16[o] = UInt16(0xD800 + (v >> 10)); u16[o + 1] = UInt16(0xDC00 + (v & 0x3FF)); o += 2
            } else { u16[o] = UInt16(cp); o += 1 }
            i += len
        }
        return o
    }

    /// New +1 string from UTF-8 bytes.
    mutating func makeStr(_ b: UnsafeBufferPointer<UInt8>) -> JustDOMStr {
        if isASCII(b) { return arena.string(latin1: b) }
        let n = decode(b)
        return arena.string(utf16: UnsafeBufferPointer(start: u16, count: n))
    }

    // MARK: node creation

    @inline(__always) func newText(_ s: JustDOMStr) -> JustNodeRef {
        arena.createCharacterData(type: JustNodeType.text, data: s, ownerDocument: ownerDoc)
    }

    /// Creates the element for the current start tag (attributes from the tokenizer when `t.attrs`).
    mutating func createElement(for t: JHTok, ns: UInt8) -> (JustNodeRef, JHSE) {
        let e = ent(t.name)
        let tag: UInt32
        var mixed = false
        if ns == JustNS.svg { tag = e.svgAtom; mixed = e.svgMixed } else { tag = e.atom }
        let node = arena.createElement(tag: tag, ns: ns, mixedCase: mixed, ownerDocument: ownerDoc)
        var fl: UInt8 = 0
        if t.attrs {
            let n = tk.token.attrCount
            for i in 0..<n {
                let a = tk.attr(i)
                let ae = ent(a.nameAtom)
                var name = ae.atom
                var flags: UInt32 = 0
                if ns == JustNS.svg { name = ae.svgAttr } else if ns == JustNS.mathml { name = ae.mathAttr }
                if ns != JustNS.html { flags = UInt32(ae.attrNS) }
                let v = makeStr(tk.bytes(a.value))
                arena.appendParsedAttr(node, name: name, value: v, flags: flags)
                if ns == JustNS.mathml && e.tid == .annotationxml && ae.attrKind == JHA.encoding && fl == 0 {
                    let b = tk.bytes(a.value)
                    if asciiEquals(b, "text/html") || asciiEquals(b, "application/xhtml+xml") { fl = 1 }
                }
                v.release()
            }
        }
        if ns == JustNS.html {
            if t.tid == .script && fragment { node.set(JustNodeFlag.scriptAlreadyStarted, true) }
            if t.tid == .template {
                let f = arena.createFragment(ownerDocument: ownerDoc)
                arena.setTemplateContent(host: node, fragment: f)
                f.release()
            }
        }
        return (node, JHSE(p: node.p, lname: t.name, tid: t.tid, ns: ns, fl: fl))
    }

    func asciiEquals(_ b: UnsafeBufferPointer<UInt8>, _ s: StaticString) -> Bool {
        guard b.count == s.utf8CodeUnitCount else { return false }
        let p = s.utf8Start
        for i in 0..<b.count {
            var c = b[i]
            if c >= 0x41 && c <= 0x5A { c |= 0x20 }
            if c != p[i] { return false }
        }
        return true
    }

    /// Clones an element for re-creation (adoption agency, reconstruct): same tag and attributes.
    mutating func cloneElement(_ old: JustNodePtr, tid: JHT) -> JustNodeRef {
        let o = JustNodeRef(old)
        let n = arena.createElement(tag: o.tag, ns: JustNS.html, ownerDocument: ownerDoc)
        for i in 0..<o.attributeCount {
            arena.setAttr(n, name: o.attributeName(at: i), value: o.attributeValue(at: i), flags: o.attributeFlags(at: i))
        }
        return n
    }

    // MARK: insertion location

    func templateContentOf(_ p: JustNodePtr) -> JustNodePtr? { p.pointee.ext?.pointee.templateContent }

    /// §13.2.6.1 appropriate place for inserting a node (`target` nil: the current node, or the root when the stack is empty).
    func place(target: JHSE? = nil, forceFoster: Bool = false) -> JHPlace {
        let tgt: JustNodePtr
        var tse: JHSE? = target
        if let t = target { tgt = t.p }
        else if stack.count > 0 { tse = cur; tgt = cur.p }
        else { return JHPlace(parent: rootParent, before: nil, fostered: false) }
        var pl = JHPlace(parent: tgt, before: nil, fostered: false)
        if (foster || forceFoster), let e = tse, e.ns == JustNS.html, cat(e.tid) & JC.tableCtx != 0 {
            var lastTemplate = -1, lastTable = -1
            var i = stack.count - 1
            while i >= 0 {
                let s = stack.p[i]
                if s.ns == JustNS.html {
                    if lastTemplate < 0 && s.tid == .template { lastTemplate = i }
                    if lastTable < 0 && s.tid == .table { lastTable = i }
                    if lastTemplate >= 0 && lastTable >= 0 { break }
                }
                i -= 1
            }
            pl.fostered = true
            if lastTemplate >= 0 && (lastTable < 0 || lastTemplate > lastTable) {
                pl.parent = stack.p[lastTemplate].p
            } else if lastTable < 0 {
                pl.parent = stack.p[0].p
            } else if let par = stack.p[lastTable].p.pointee.parent {
                pl.parent = par; pl.before = stack.p[lastTable].p
            } else {
                pl.parent = stack.p[max(0, lastTable - 1)].p
            }
        }
        if let tc = templateContentOf(pl.parent) { pl.parent = tc }
        return pl
    }

    @inline(__always) func link(_ node: JustNodeRef, _ pl: JHPlace) {
        _ = arena.insertBefore(JustNodeRef(pl.parent), node, ref: pl.before.map { JustNodeRef($0) })
    }

    /// `attachLater`'s depth cap: at 512 open elements the current node closes and the new node becomes its sibling.
    mutating func depthCapped(_ pl: inout JHPlace) {
        guard !pl.fostered, stack.count >= Self.maxDepth, pl.before == nil, stack.count > 0, pl.parent == cur.p,
              let gp = pl.parent.pointee.parent else { return }
        var i = 0
        while i < attached.count { if attached[i] == pl.parent { return }; i += 1 }
        popCurrent()
        reachedMaxDepth = true
        pl.parent = gp
    }

    /// Inserts a freshly created element at the appropriate place and pushes it on the stack (consumes the +1).
    mutating func insertAndPush(_ node: JustNodeRef, _ se: JHSE) {
        var pl = place()
        depthCapped(&pl)
        attached.push(node.p)
        link(node, pl)
        stack.push(se)
    }

    mutating func insertHTMLElement(_ t: JHTok) -> JustNodeRef {
        let (n, se) = createElement(for: t, ns: JustNS.html)
        insertAndPush(n, se)
        return n
    }

    /// Insert a void-ish element: created, linked, not pushed (the +1 is dropped).
    mutating func insertVoid(_ t: JHTok) {
        let (n, _) = createElement(for: t, ns: JustNS.html)
        var pl = place()
        depthCapped(&pl)
        attached.push(n.p)
        link(n, pl)
        n.release()
    }

    mutating func insertSynthetic(_ t: JHT) -> JustNodeRef {
        var tok = JHTok(kind: .startTag)
        tok.name = lid(t); tok.tid = t
        return insertHTMLElement(tok)
    }

    mutating func insertForeignElement(_ t: JHTok, ns: UInt8) {
        let (n, se) = createElement(for: t, ns: ns)
        insertAndPush(n, se)
        if t.selfClosing { popCurrent() }
    }

    mutating func insertText(_ b: UnsafeBufferPointer<UInt8>) {
        guard b.count > 0 else { return }
        let pl = place()
        let prev: JustNodePtr? = pl.before != nil ? pl.before!.pointee.prev : pl.parent.pointee.lastChild
        if let p = prev, p.pointee.type == JustNodeType.text {
            if isASCII(b) { arena.appendData(JustNodeRef(p), latin1: b) }
            else {
                let n = decode(b)
                arena.appendData(JustNodeRef(p), utf16: UnsafeBufferPointer(start: u16, count: n))
            }
            return
        }
        let s = makeStr(b)
        let tn = newText(s)
        link(tn, pl)
        tn.release()
    }

    mutating func insertText(_ s: StaticString) {
        insertText(UnsafeBufferPointer(start: s.utf8Start, count: s.utf8CodeUnitCount))
    }

    mutating func insertComment(_ b: UnsafeBufferPointer<UInt8>, at: JustNodePtr? = nil) {
        let s = makeStr(b)
        let c = arena.createCharacterData(type: JustNodeType.comment, data: s, ownerDocument: ownerDoc)
        if let t = at {
            _ = arena.appendChild(JustNodeRef(t), c)
        } else {
            var pl = place()
            depthCapped(&pl)
            link(c, pl)
        }
        c.release()
    }

    // MARK: active formatting elements

    func onStack(_ p: JustNodePtr) -> Bool { stackIndex(of: p) != nil }

    func sameAttributes(_ a: JustNodePtr, _ b: JustNodePtr) -> Bool {
        let x = JustNodeRef(a), y = JustNodeRef(b)
        guard x.attributeCount == y.attributeCount else { return false }
        for i in 0..<x.attributeCount {
            guard let v = y.attribute(x.attributeName(at: i)), v.equals(x.attributeValue(at: i)) else { return false }
        }
        return true
    }

    /// Noah's Ark clause, then push (the list takes its own +1).
    mutating func pushFormatting(_ n: JustNodePtr, _ tid: JHT) {
        var matches = 0
        var earliest = -1
        var i = afe.count - 1
        while i >= 0 {
            let e = afe[i]
            guard let ep = e.p else { break }
            if e.tid == tid && JustNodeRef(ep).tag == JustNodeRef(n).tag && sameAttributes(ep, n) { matches += 1; earliest = i }
            i -= 1
        }
        if matches >= 3 {
            let old = afe[earliest].p!
            afe.remove(at: earliest)
            arena.release(old)
        }
        arena.retain(n)
        afe.push(JHAFE(p: n, tid: tid))
    }

    mutating func clearFormattingToMarker() {
        while afe.count > 0 {
            let e = afe[afe.count - 1]
            afe.count -= 1
            if let p = e.p { arena.release(p) } else { return }
        }
    }

    mutating func removeFormatting(at i: Int) {
        let e = afe[i]
        afe.remove(at: i)
        if let p = e.p { arena.release(p) }
    }

    func afeIndex(of p: JustNodePtr) -> Int? {
        var i = afe.count - 1
        while i >= 0 { if afe[i].p == p { return i }; i -= 1 }
        return nil
    }

    mutating func reconstructFormatting() {
        guard afe.count > 0 else { return }
        let last = afe[afe.count - 1]
        guard let lp = last.p, !onStack(lp) else { return }
        var i = afe.count - 1
        while i > 0 {
            let prev = afe[i - 1]
            guard let pp = prev.p, !onStack(pp) else { break }
            i -= 1
        }
        while i < afe.count {
            let old = afe[i].p!
            let tid = afe[i].tid
            let n = cloneElement(old, tid: tid)
            let lname = lid(tid)
            insertAndPush(n, JHSE(p: n.p, lname: lname, tid: tid, ns: JustNS.html, fl: 0))
            arena.retain(n.p)
            afe[i].p = n.p
            arena.release(old)
            i += 1
        }
    }

    // MARK: adoption agency (§13.2.6.4.7)

    mutating func adoptionAgency(_ subject: JHT, name: UInt32) {
        if curIs(subject) {
            let cp = cur.p
            if afeIndex(of: cp) == nil { popCurrent(); return }
        }
        var outer = 0
        while outer < 8 {
            outer += 1
            // formatting element: last entry after the last marker with this tag
            var fIdx = -1
            var i = afe.count - 1
            while i >= 0 {
                let e = afe[i]
                if e.p == nil { break }
                if e.tid == subject { fIdx = i; break }
                i -= 1
            }
            if fIdx < 0 { anyOtherEndTag(name: name, tid: subject); return }
            let fnode = afe[fIdx].p!
            guard let sIdx = stackIndex(of: fnode) else { removeFormatting(at: fIdx); return }
            if !hasNodeInScope(fnode) { return }
            // furthest block
            var fbIdx = -1
            var k = sIdx + 1
            while k < stack.count { if isSpecial(stack.p[k]) { fbIdx = k; break }; k += 1 }
            if fbIdx < 0 {
                while stack.count > sIdx { popCurrent() }
                removeFormatting(at: fIdx)
                return
            }
            let furthest = stack.p[fbIdx]
            let common = stack.p[sIdx - 1]
            var bookmark = fIdx
            var lastNode = furthest.p
            var nodeIdx = fbIdx
            var inner = 0
            while true {
                inner += 1
                nodeIdx -= 1
                if nodeIdx < 0 { break }
                let nse = stack.p[nodeIdx]
                if nse.p == fnode { break }
                let aIdx = afeIndex(of: nse.p)
                if inner > 3, let ai = aIdx {
                    removeFormatting(at: ai)
                    if ai < bookmark { bookmark -= 1 }
                    removeFromStack(at: nodeIdx)
                    continue
                }
                guard let ai = aIdx else { removeFromStack(at: nodeIdx); continue }
                let tid = afe[ai].tid
                let nn = cloneElement(nse.p, tid: tid)
                // replace in the list and on the stack (each owns +1)
                let oldAFE = afe[ai].p!
                arena.retain(nn.p)
                afe[ai].p = nn.p
                arena.release(oldAFE)
                let oldSE = stack.p[nodeIdx]
                stack.p[nodeIdx] = JHSE(p: nn.p, lname: oldSE.lname, tid: oldSE.tid, ns: JustNS.html, fl: 0)   // takes the create +1
                arena.release(oldSE.p)
                if lastNode == furthest.p { bookmark = ai + 1 }
                _ = arena.appendChild(nn, JustNodeRef(lastNode))
                lastNode = nn.p
            }
            // insert lastNode at the appropriate place using the common ancestor as override target
            let commonIsTableish = common.ns == JustNS.html && cat(common.tid) & JC.tableCtx != 0
            let pl = place(target: common, forceFoster: commonIsTableish)
            link(JustNodeRef(lastNode), pl)
            // new element for the formatting element's token, adopting the furthest block's children
            let fe = cloneElement(fnode, tid: subject)
            while let c = furthest.p.pointee.firstChild { _ = arena.appendChild(fe, JustNodeRef(c)) }
            _ = arena.appendChild(JustNodeRef(furthest.p), fe)
            // list: remove the old, insert the new at the bookmark
            removeFormatting(at: fIdx)
            if fIdx < bookmark { bookmark -= 1 }
            bookmark = min(max(bookmark, 0), afe.count)
            arena.retain(fe.p)
            afe.insert(JHAFE(p: fe.p, tid: subject), at: bookmark)
            // stack: remove the old, insert the new just below the furthest block
            if let si = stackIndex(of: fnode) { removeFromStack(at: si) }
            let fbNow = stackIndex(of: furthest.p) ?? (stack.count - 1)
            stack.insert(JHSE(p: fe.p, lname: lid(subject), tid: subject, ns: JustNS.html, fl: 0), at: fbNow + 1)   // takes the create +1
        }
    }

    // MARK: reset insertion mode

    mutating func resetInsertionMode() {
        var last = false
        var i = stack.count - 1
        while i >= 0 {
            var e = stack.p[i]
            if i == 0 {
                last = true
                if fragment, let c = ctx { e = c }
            }
            if e.ns == JustNS.html {
                switch e.tid {
                case .select:
                    if !last {
                        var a = i
                        while a > 0 {
                            a -= 1
                            let an = stack.p[a]
                            if isH(an, .template) { break }
                            if isH(an, .table) { mode = .inSelectInTable; return }
                        }
                    }
                    mode = .inSelect; return
                case .td, .th: if !last { mode = .inCell; return }
                case .tr: mode = .inRow; return
                case .tbody, .thead, .tfoot: mode = .inTableBody; return
                case .caption: mode = .inCaption; return
                case .colgroup: mode = .inColumnGroup; return
                case .table: mode = .inTable; return
                case .template:
                    mode = templateModes.count > 0 ? JHMode(rawValue: templateModes[templateModes.count - 1])! : .inBody
                    return
                case .head: if !last { mode = .inHead; return }
                case .body: mode = .inBody; return
                case .frameset: mode = .inFrameset; return
                case .html: mode = headEl == nil ? .beforeHead : .afterHead; return
                default: break
                }
            }
            if last { mode = .inBody; return }
            i -= 1
        }
        mode = .inBody
    }

    // MARK: dispatcher

    mutating func dispatch(_ t: JHTok) {
        if useForeignRules(t) { foreignContent(t) } else { process(t) }
    }

    mutating func reprocess(_ t: JHTok, in m: JHMode) {
        mode = m
        dispatch(t)
    }

    func isHTMLIntegrationPoint(_ e: JHSE) -> Bool {
        if e.ns == JustNS.mathml { return e.tid == .annotationxml && e.fl != 0 }
        if e.ns == JustNS.svg { return e.tid == .foreignobject || e.tid == .desc || e.tid == .title }
        return false
    }

    func isMathTextIP(_ e: JHSE) -> Bool { e.ns == JustNS.mathml && cat(e.tid) & JC.mathTextIP != 0 }

    func useForeignRules(_ t: JHTok) -> Bool {
        guard let a = adjustedCurrent, a.ns != JustNS.html else { return false }
        if isMathTextIP(a) {
            if t.kind == .startTag && t.tid != .mglyph && t.tid != .malignmark { return false }
            if t.kind == .text { return false }
        }
        if a.ns == JustNS.mathml && a.tid == .annotationxml && t.kind == .startTag && t.tid == .svg { return false }
        if isHTMLIntegrationPoint(a) && (t.kind == .startTag || t.kind == .text) { return false }
        return true
    }

    mutating func process(_ t: JHTok) {
        switch mode {
        case .initial: initialMode(t)
        case .beforeHTML: beforeHTMLMode(t)
        case .beforeHead: beforeHeadMode(t)
        case .inHead: inHeadMode(t)
        case .inHeadNoscript: inHeadNoscriptMode(t)
        case .afterHead: afterHeadMode(t)
        case .inBody: inBodyMode(t)
        case .text: textMode(t)
        case .inTable: inTableMode(t)
        case .inTableText: inTableTextMode(t)
        case .inCaption: inCaptionMode(t)
        case .inColumnGroup: inColumnGroupMode(t)
        case .inTableBody: inTableBodyMode(t)
        case .inRow: inRowMode(t)
        case .inCell: inCellMode(t)
        case .inSelect: inSelectMode(t)
        case .inSelectInTable: inSelectInTableMode(t)
        case .inTemplate: inTemplateMode(t)
        case .afterBody: afterBodyMode(t)
        case .inFrameset: inFramesetMode(t)
        case .afterFrameset: afterFramesetMode(t)
        case .afterAfterBody: afterAfterBodyMode(t)
        case .afterAfterFrameset: afterAfterFramesetMode(t)
        }
    }

    // MARK: EOF

    mutating func dispatchEOF() {
        while true {
            switch mode {
            case .initial: quirks = 1; mode = .beforeHTML
            case .beforeHTML: createHTMLRoot(nil); mode = .beforeHead
            case .beforeHead:
                let h = insertSynthetic(.head)
                headEl = h.p; arena.retain(h.p)
                mode = .inHead
            case .inHead: popCurrent(); mode = .afterHead
            case .inHeadNoscript: popCurrent(); mode = .inHead
            case .afterHead: _ = insertSynthetic(.body); mode = .inBody
            case .inBody, .inTable, .inCaption, .inColumnGroup, .inTableBody, .inRow, .inCell, .inSelect,
                 .inSelectInTable, .inTemplate:
                // "process using the rules for in template" when template modes are pending, else stop.
                if templateModes.count == 0 || !templateOnStack { return }
                popUntil(.template)
                clearFormattingToMarker()
                if templateModes.count > 0 { templateModes.count -= 1 }
                resetInsertionMode()
            case .text:
                if curIs(.script) { cur.p.pointee.flags |= JustNodeFlag.scriptAlreadyStarted }
                popCurrent()
                mode = originalMode
            case .inTableText:
                flushPendingTableText()
                mode = originalMode
            case .afterBody, .inFrameset, .afterFrameset, .afterAfterBody, .afterAfterFrameset:
                return
            }
        }
    }
}

// MARK: - Insertion modes

nonisolated extension JustHTMLTreeBuilder {

    // MARK: byte helpers

    @inline(__always) func isWS(_ c: UInt8) -> Bool { c == 0x20 || c == 0x0A || c == 0x09 || c == 0x0C || c == 0x0D }

    func leadingWS(_ b: UnsafeBufferPointer<UInt8>) -> Int {
        var i = 0
        while i < b.count && isWS(b[i]) { i += 1 }
        return i
    }

    func allWS(_ b: UnsafeBufferPointer<UInt8>) -> Bool { leadingWS(b) == b.count }

    func slice(_ b: UnsafeBufferPointer<UInt8>, from i: Int) -> UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(start: b.baseAddress.map { $0 + i }, count: b.count - i)
    }

    func prefix(_ b: UnsafeBufferPointer<UInt8>, _ n: Int) -> UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(start: b.baseAddress, count: n)
    }

    func textTok(_ b: UnsafeBufferPointer<UInt8>) -> JHTok {
        var t = JHTok(kind: .text)
        t.text = b
        return t
    }

    /// `b` without NUL bytes (a view into `scratch` when any were present).
    mutating func withoutNUL(_ b: UnsafeBufferPointer<UInt8>) -> UnsafeBufferPointer<UInt8> {
        guard let base = b.baseAddress, memchr(base, 0, b.count) != nil else { return b }
        scratch.count = 0
        for c in b where c != 0 { scratch.append(c) }
        return UnsafeBufferPointer(start: scratch.p, count: scratch.count)
    }

    func findAttr(_ kind: UInt8) -> JustHTMLSlice? {
        let n = tk.token.attrCount
        for i in 0..<n {
            let a = tk.attr(i)
            if ent(a.nameAtom).attrKind == kind { return a.value }
        }
        return nil
    }

    func hasHiddenType() -> Bool {
        guard let v = findAttr(JHA.type) else { return false }
        return asciiEquals(tk.bytes(v), "hidden")
    }

    mutating func mergeAttributes(into p: JustNodePtr) {
        let node = JustNodeRef(p)
        for i in 0..<tk.token.attrCount {
            let a = tk.attr(i)
            let v = makeStr(tk.bytes(a.value))
            arena.appendParsedAttr(node, name: ent(a.nameAtom).atom, value: v)
            v.release()
        }
    }

    mutating func setTableMode(_ m: JHMode) {
        mode = m
        if reachedMaxDepth { resetInsertionMode() }
    }

    // MARK: doctype / quirks

    mutating func handleDoctype() {
        let tok = tk.token
        let nb = tok.hasName ? names.pointee.bytes(tok.nameAtom) : UnsafeBufferPointer<UInt8>(start: nil, count: 0)
        let pb = tok.hasPublicID ? tk.bytes(tok.publicID) : UnsafeBufferPointer<UInt8>(start: nil, count: 0)
        let sb = tok.hasSystemID ? tk.bytes(tok.systemID) : UnsafeBufferPointer<UInt8>(start: nil, count: 0)
        let name = String(decoding: nb, as: UTF8.self)
        let pub = String(decoding: pb, as: UTF8.self)
        let sys = String(decoding: sb, as: UTF8.self)
        let ns = makeStr(nb), ps = makeStr(pb), ss = makeStr(sb)
        let node = arena.createDoctype(name: ns, publicId: ps, systemId: ss, ownerDocument: ownerDoc)
        ns.release(); ps.release(); ss.release()
        _ = arena.appendChild(JustNodeRef(rootParent), node)
        node.release()
        quirks = Self.quirksMode(forceQuirks: tok.forceQuirks, name: name, publicID: tok.hasPublicID ? pub : nil,
                                 systemID: tok.hasSystemID ? sys : nil)
        docNode?.quirksMode = quirks
    }

    /// §13.2.6.4.1: 0 no-quirks, 1 quirks, 2 limited-quirks.
    static func quirksMode(forceQuirks: Bool, name: String, publicID: String?, systemID: String?) -> UInt8 {
        if forceQuirks || name != "html" { return 1 }
        let pub = (publicID ?? "").lowercased()
        let sys = (systemID ?? "").lowercased()
        if pub == "-//w3o//dtd w3 html strict 3.0//en//" || pub == "-/w3c/dtd html 4.0 transitional/en" || pub == "html" { return 1 }
        if sys == "http://www.ibm.com/data/dtd/v11/ibmxhtml1-transitional.dtd" { return 1 }
        for p in quirkPrefixes where pub.hasPrefix(p) { return 1 }
        if systemID == nil, pub.hasPrefix("-//w3c//dtd html 4.01 frameset//") || pub.hasPrefix("-//w3c//dtd html 4.01 transitional//") { return 1 }
        if pub.hasPrefix("-//w3c//dtd xhtml 1.0 frameset//") || pub.hasPrefix("-//w3c//dtd xhtml 1.0 transitional//") { return 2 }
        if systemID != nil, pub.hasPrefix("-//w3c//dtd html 4.01 frameset//") || pub.hasPrefix("-//w3c//dtd html 4.01 transitional//") { return 2 }
        return 0
    }

    static let quirkPrefixes: [String] = [
        "+//silmaril//dtd html pro v0r11 19970101//", "-//as//dtd html 3.0 aswedit + extensions//",
        "-//advasoft ltd//dtd html 3.0 aswedit + extensions//", "-//ietf//dtd html 2.0 level 1//",
        "-//ietf//dtd html 2.0 level 2//", "-//ietf//dtd html 2.0 strict level 1//",
        "-//ietf//dtd html 2.0 strict level 2//", "-//ietf//dtd html 2.0 strict//", "-//ietf//dtd html 2.0//",
        "-//ietf//dtd html 2.1e//", "-//ietf//dtd html 3.0//", "-//ietf//dtd html 3.2 final//",
        "-//ietf//dtd html 3.2//", "-//ietf//dtd html 3//", "-//ietf//dtd html level 0//",
        "-//ietf//dtd html level 1//", "-//ietf//dtd html level 2//", "-//ietf//dtd html level 3//",
        "-//ietf//dtd html strict level 0//", "-//ietf//dtd html strict level 1//",
        "-//ietf//dtd html strict level 2//", "-//ietf//dtd html strict level 3//", "-//ietf//dtd html strict//",
        "-//ietf//dtd html//", "-//metrius//dtd metrius presentational//",
        "-//microsoft//dtd internet explorer 2.0 html strict//", "-//microsoft//dtd internet explorer 2.0 html//",
        "-//microsoft//dtd internet explorer 2.0 tables//", "-//microsoft//dtd internet explorer 3.0 html strict//",
        "-//microsoft//dtd internet explorer 3.0 html//", "-//microsoft//dtd internet explorer 3.0 tables//",
        "-//netscape comm. corp.//dtd html//", "-//netscape comm. corp.//dtd strict html//",
        "-//o'reilly and associates//dtd html 2.0//", "-//o'reilly and associates//dtd html extended 1.0//",
        "-//o'reilly and associates//dtd html extended relaxed 1.0//", "-//sq//dtd html 2.0 hotmetal + extensions//",
        "-//softquad software//dtd hotmetal pro 6.0::19990601::extensions to html 4.0//",
        "-//softquad//dtd hotmetal pro 4.0::19971010::extensions to html 4.0//", "-//spyglass//dtd html 2.0 extended//",
        "-//sun microsystems corp.//dtd hotjava html//", "-//sun microsystems corp.//dtd hotjava strict html//",
        "-//w3c//dtd html 3 1995-03-24//", "-//w3c//dtd html 3.2 draft//", "-//w3c//dtd html 3.2 final//",
        "-//w3c//dtd html 3.2//", "-//w3c//dtd html 3.2s draft//", "-//w3c//dtd html 4.0 frameset//",
        "-//w3c//dtd html 4.0 transitional//", "-//w3c//dtd html experimental 19960712//",
        "-//w3c//dtd html experimental 970421//", "-//w3c//dtd w3 html//", "-//w3o//dtd w3 html 3.0//",
        "-//webtechs//dtd mozilla html 2.0//", "-//webtechs//dtd mozilla html//",
    ]

    // MARK: initial .. afterHead

    mutating func createHTMLRoot(_ t: JHTok?) {
        var tok = t ?? JHTok(kind: .startTag)
        if t == nil { tok.name = lid(.html); tok.tid = .html; tok.attrs = false }
        let (n, se) = createElement(for: tok, ns: JustNS.html)
        _ = arena.appendChild(JustNodeRef(rootParent), n)
        stack.push(se)
    }

    mutating func initialMode(_ t: JHTok) {
        switch t.kind {
        case .text:
            let k = leadingWS(t.text)
            if k == t.text.count { return }
            quirks = 1; docNode?.quirksMode = 1
            reprocess(textTok(slice(t.text, from: k)), in: .beforeHTML)
        case .comment: insertComment(t.text, at: rootParent)
        case .doctype: handleDoctype(); mode = .beforeHTML
        default:
            quirks = 1; docNode?.quirksMode = 1
            reprocess(t, in: .beforeHTML)
        }
    }

    mutating func beforeHTMLMode(_ t: JHTok) {
        switch t.kind {
        case .doctype: return
        case .comment: insertComment(t.text, at: rootParent)
        case .text:
            let k = leadingWS(t.text)
            if k == t.text.count { return }
            createHTMLRoot(nil)
            reprocess(textTok(slice(t.text, from: k)), in: .beforeHead)
        case .startTag where t.tid == .html:
            createHTMLRoot(t); mode = .beforeHead
        case .endTag:
            if t.tid == .head || t.tid == .body || t.tid == .html || t.tid == .br {
                createHTMLRoot(nil); reprocess(t, in: .beforeHead)
            }
        default:
            createHTMLRoot(nil); reprocess(t, in: .beforeHead)
        }
    }

    mutating func beforeHeadMode(_ t: JHTok) {
        switch t.kind {
        case .doctype: return
        case .comment: insertComment(t.text)
        case .text:
            let k = leadingWS(t.text)
            if k == t.text.count { return }
            insertHead(nil)
            reprocess(textTok(slice(t.text, from: k)), in: .inHead)
        case .startTag where t.tid == .html: inBodyMode(t)
        case .startTag where t.tid == .head:
            insertHead(t); mode = .inHead
        case .endTag:
            if t.tid == .head || t.tid == .body || t.tid == .html || t.tid == .br {
                insertHead(nil); reprocess(t, in: .inHead)
            }
        default:
            insertHead(nil); reprocess(t, in: .inHead)
        }
    }

    mutating func insertHead(_ t: JHTok?) {
        let n: JustNodeRef
        if let t { n = insertHTMLElement(t) } else { n = insertSynthetic(.head) }
        arena.retain(n.p)
        if let old = headEl { arena.release(old) }
        headEl = n.p
    }

    mutating func genericText(_ t: JHTok, raw: Bool) {
        _ = insertHTMLElement(t)
        tk.contentState = raw ? .rawtext : .rcdata
        originalMode = mode
        mode = .text
    }

    func validShadowHost(_ e: JHSE) -> Bool {
        guard e.ns == JustNS.html else { return false }
        switch e.tid {
        case .article, .aside, .blockquote, .body, .div, .footer, .h1, .h2, .h3, .h4, .h5, .h6, .header, .main, .nav,
             .p, .section, .span: return true
        case .unknown: break
        default: return false
        }
        let b = names.pointee.bytes(e.lname)
        guard b.count > 0, b[0] >= 0x61, b[0] <= 0x7A else { return false }
        var dash = false
        for c in b {
            if c == 0x2D { dash = true }
            if c >= 0x41 && c <= 0x5A { return false }
        }
        if !dash { return false }
        let s = String(decoding: b, as: UTF8.self)
        switch s {
        case "annotation-xml", "color-profile", "font-face", "font-face-src", "font-face-uri", "font-face-format",
             "font-face-name", "missing-glyph": return false
        default: return true
        }
    }

    /// `<template>` start tag in head rules, including declarative shadow roots.
    mutating func startTemplate(_ t: JHTok) {
        var done = false
        if allowDSD, let host = adjustedCurrent, validShadowHost(host), host.p.pointee.ext?.pointee.shadowRoot == nil,
           let mv = findAttr(JHA.shadowMode) {
            let mb = tk.bytes(mv)
            let open = asciiEquals(mb, "open")
            if open || asciiEquals(mb, "closed") {
                var flags: UInt8 = JustHTMLShadowFlags.declarative
                if open { flags |= JustHTMLShadowFlags.open }
                if findAttr(JHA.shadowDelegates) != nil { flags |= JustHTMLShadowFlags.delegatesFocus }
                if findAttr(JHA.shadowClonable) != nil { flags |= JustHTMLShadowFlags.clonable }
                if findAttr(JHA.shadowSerializable) != nil { flags |= JustHTMLShadowFlags.serializable }
                let root = arena.createShadowRoot(ownerDocument: ownerDoc)
                if arena.setShadowRoot(host: JustNodeRef(host.p), root: root) {
                    root.ensureExt().pointee.shadowFlags = flags
                    let (n, se) = createElement(for: t, ns: JustNS.html)
                    arena.setTemplateContent(host: n, fragment: root)   // the shadow root is the template's contents
                    stack.push(se)                                      // not inserted into the tree
                    done = true
                }
                root.release()
            }
        }
        if !done { _ = insertHTMLElement(t) }
        afe.push(JHAFE(p: nil, tid: .unknown))
        framesetOK = false
        mode = .inTemplate
        templateModes.push(JHMode.inTemplate.rawValue)
    }

    mutating func closeTemplate() {
        guard templateOnStack else { return }
        generateImpliedEndTagsThoroughly()
        popUntil(.template)
        clearFormattingToMarker()
        if templateModes.count > 0 { templateModes.count -= 1 }
        resetInsertionMode()
    }

    mutating func inHeadMode(_ t: JHTok) {
        switch t.kind {
        case .doctype: return
        case .comment: insertComment(t.text)
        case .text:
            let k = leadingWS(t.text)
            if k > 0 { insertText(prefix(t.text, k)) }
            if k == t.text.count { return }
            popCurrent()
            reprocess(textTok(slice(t.text, from: k)), in: .afterHead)
        case .startTag:
            switch t.tid {
            case .html: inBodyMode(t)
            case .base, .basefont, .bgsound, .link, .meta: insertVoid(t)
            case .title: genericText(t, raw: false)
            case .noscript:
                if scripting { genericText(t, raw: true) } else { _ = insertHTMLElement(t); mode = .inHeadNoscript }
            case .noframes, .style: genericText(t, raw: true)
            case .script:
                _ = insertHTMLElement(t)
                tk.contentState = .scriptData
                originalMode = mode
                mode = .text
            case .template: startTemplate(t)
            case .head: return
            default:
                popCurrent()
                reprocess(t, in: .afterHead)
            }
        case .endTag:
            switch t.tid {
            case .head: popCurrent(); mode = .afterHead
            case .body, .html, .br:
                popCurrent(); reprocess(t, in: .afterHead)
            case .template: closeTemplate()
            default: return
            }
        case .eof: return
        }
    }

    mutating func inHeadNoscriptMode(_ t: JHTok) {
        switch t.kind {
        case .doctype: return
        case .startTag where t.tid == .html: inBodyMode(t)
        case .endTag where t.tid == .noscript: popCurrent(); mode = .inHead
        case .comment: inHeadMode(t)
        case .text:
            let k = leadingWS(t.text)
            if k > 0 { inHeadMode(textTok(prefix(t.text, k))) }
            if k == t.text.count { return }
            popCurrent()
            reprocess(textTok(slice(t.text, from: k)), in: .inHead)
        case .startTag where t.tid == .basefont || t.tid == .bgsound || t.tid == .link || t.tid == .meta
            || t.tid == .noframes || t.tid == .style:
            inHeadMode(t)
        case .startTag where t.tid == .head || t.tid == .noscript: return
        case .endTag where t.tid != .br: return
        default:
            popCurrent()
            reprocess(t, in: .inHead)
        }
    }

    mutating func afterHeadMode(_ t: JHTok) {
        switch t.kind {
        case .doctype: return
        case .comment: insertComment(t.text)
        case .text:
            let k = leadingWS(t.text)
            if k > 0 { insertText(prefix(t.text, k)) }
            if k == t.text.count { return }
            _ = insertSynthetic(.body)
            reprocess(textTok(slice(t.text, from: k)), in: .inBody)
        case .startTag:
            switch t.tid {
            case .html: inBodyMode(t)
            case .body:
                _ = insertHTMLElement(t); framesetOK = false; mode = .inBody
            case .frameset:
                _ = insertHTMLElement(t); mode = .inFrameset
            case .base, .basefont, .bgsound, .link, .meta, .noframes, .script, .style, .template, .title:
                if let h = headEl {
                    arena.retain(h)
                    stack.push(JHSE(p: h, lname: lid(.head), tid: .head, ns: JustNS.html, fl: 0))
                    inHeadMode(t)
                    if let i = stackIndex(of: h) { removeFromStack(at: i) }
                } else { inHeadMode(t) }
            case .head: return
            default:
                _ = insertSynthetic(.body)
                reprocess(t, in: .inBody)
            }
        case .endTag:
            switch t.tid {
            case .template: inHeadMode(t)
            case .body, .html, .br:
                _ = insertSynthetic(.body); reprocess(t, in: .inBody)
            default: return
            }
        case .eof: return
        }
    }

    // MARK: text

    mutating func textMode(_ t: JHTok) {
        switch t.kind {
        case .text: insertText(t.text)
        case .endTag:
            if pausesAtScripts, curIs(.script) { completedScript = cur.p }
            popCurrent()
            mode = originalMode
        default:
            popCurrent()
            mode = originalMode
            dispatch(t)
        }
    }

    // MARK: in body

    mutating func inBodyMode(_ t: JHTok) {
        switch t.kind {
        case .doctype, .eof: return
        case .comment: insertComment(t.text)
        case .text:
            let b = withoutNUL(t.text)
            guard b.count > 0 else { return }
            reconstructFormatting()
            insertText(b)
            if !allWS(b) { framesetOK = false }
        case .startTag: inBodyStart(t)
        case .endTag: inBodyEnd(t)
        }
    }

    mutating func inBodyStart(_ t: JHTok) {
        let c = cat(t.tid)
        if c & JC.inHeadStart != 0 { inHeadMode(t); return }
        if c & JC.pCloser != 0 { closePIfInButtonScope(); _ = insertHTMLElement(t); return }
        if c & JC.heading != 0 {
            closePIfInButtonScope()
            if curCat(JC.heading) { popCurrent() }
            _ = insertHTMLElement(t)
            return
        }
        if c & JC.formatting != 0 && t.tid != .a && t.tid != .nobr {
            reconstructFormatting()
            let n = insertHTMLElement(t)
            pushFormatting(n.p, t.tid)
            return
        }
        switch t.tid {
        case .html:
            if templateOnStack { return }
            mergeAttributes(into: stack.p[0].p)
        case .body:
            guard stack.count > 1, isH(stack.p[1], .body), !templateOnStack else { return }
            framesetOK = false
            mergeAttributes(into: stack.p[1].p)
        case .frameset:
            guard framesetOK, stack.count > 1, isH(stack.p[1], .body) else { return }
            let body = stack.p[1].p
            if body.pointee.parent != nil { arena.remove(JustNodeRef(body)) }
            while stack.count > 1 { popCurrent() }
            _ = insertHTMLElement(t)
            mode = .inFrameset
        case .pre, .listing:
            closePIfInButtonScope(); _ = insertHTMLElement(t); ignoreLF = true; framesetOK = false
        case .form:
            if formEl != nil && !templateOnStack { return }
            closePIfInButtonScope()
            let n = insertHTMLElement(t)
            if !templateOnStack { arena.retain(n.p); formEl = n.p }
        case .li:
            framesetOK = false
            var i = stack.count - 1
            while i >= 0 {
                let e = stack.p[i]
                if isH(e, .li) { generateImpliedEndTags(except: .li); popUntil(.li); break }
                if isSpecial(e) && !(isH(e, .address) || isH(e, .div) || isH(e, .p)) { break }
                i -= 1
            }
            closePIfInButtonScope()
            _ = insertHTMLElement(t)
        case .dd, .dt:
            framesetOK = false
            var i = stack.count - 1
            while i >= 0 {
                let e = stack.p[i]
                if isH(e, .dd) { generateImpliedEndTags(except: .dd); popUntil(.dd); break }
                if isH(e, .dt) { generateImpliedEndTags(except: .dt); popUntil(.dt); break }
                if isSpecial(e) && !(isH(e, .address) || isH(e, .div) || isH(e, .p)) { break }
                i -= 1
            }
            closePIfInButtonScope()
            _ = insertHTMLElement(t)
        case .plaintext:
            closePIfInButtonScope(); _ = insertHTMLElement(t); tk.contentState = .plaintext
        case .button:
            if hasInScope(.button) { generateImpliedEndTags(); popUntil(.button) }
            reconstructFormatting(); _ = insertHTMLElement(t); framesetOK = false
        case .a:
            var idx = -1
            var i = afe.count - 1
            while i >= 0 {
                if afe[i].p == nil { break }
                if afe[i].tid == .a { idx = i; break }
                i -= 1
            }
            if idx >= 0 {
                let el = afe[idx].p!
                arena.retain(el)
                adoptionAgency(.a, name: t.name)
                if let ai = afeIndex(of: el) { removeFormatting(at: ai) }
                if let si = stackIndex(of: el) { removeFromStack(at: si) }
                arena.release(el)
            }
            reconstructFormatting()
            let n = insertHTMLElement(t)
            pushFormatting(n.p, .a)
        case .nobr:
            reconstructFormatting()
            if hasInScope(.nobr) { adoptionAgency(.nobr, name: t.name); reconstructFormatting() }
            let n = insertHTMLElement(t)
            pushFormatting(n.p, .nobr)
        case .applet, .marquee, .object:
            reconstructFormatting(); _ = insertHTMLElement(t)
            afe.push(JHAFE(p: nil, tid: .unknown)); framesetOK = false
        case .table:
            if quirks != 1 { closePIfInButtonScope() }
            _ = insertHTMLElement(t)
            framesetOK = false
            mode = .inTable
            if reachedMaxDepth { resetInsertionMode() }
        case .area, .br, .embed, .img, .keygen, .wbr:
            reconstructFormatting(); insertVoid(t); framesetOK = false
        case .input:
            reconstructFormatting(); let hidden = hasHiddenType(); insertVoid(t)
            if !hidden { framesetOK = false }
        case .param, .source, .track: insertVoid(t)
        case .hr: closePIfInButtonScope(); insertVoid(t); framesetOK = false
        case .image:
            var t2 = t
            t2.tid = .img; t2.name = lid(.img)
            inBodyStart(t2)
        case .textarea:
            _ = insertHTMLElement(t)
            ignoreLF = true
            tk.contentState = .rcdata
            originalMode = mode
            framesetOK = false
            mode = .text
        case .xmp:
            closePIfInButtonScope(); reconstructFormatting(); framesetOK = false; genericText(t, raw: true)
        case .iframe: framesetOK = false; genericText(t, raw: true)
        case .noembed: genericText(t, raw: true)
        case .noscript:
            if scripting { genericText(t, raw: true) } else { reconstructFormatting(); _ = insertHTMLElement(t) }
        case .select:
            reconstructFormatting(); _ = insertHTMLElement(t); framesetOK = false
            switch mode {
            case .inTable, .inCaption, .inTableBody, .inRow, .inCell: mode = .inSelectInTable
            default: mode = .inSelect
            }
        case .optgroup, .option:
            if curIs(.option) { popCurrent() }
            reconstructFormatting(); _ = insertHTMLElement(t)
        case .rb, .rtc:
            if hasInScope(.ruby) { generateImpliedEndTags() }
            _ = insertHTMLElement(t)
        case .rp, .rt:
            if hasInScope(.ruby) { generateImpliedEndTags(except: .rtc) }
            _ = insertHTMLElement(t)
        case .math: reconstructFormatting(); insertForeignElement(t, ns: JustNS.mathml)
        case .svg: reconstructFormatting(); insertForeignElement(t, ns: JustNS.svg)
        case .caption, .col, .colgroup, .frame, .head, .tbody, .td, .tfoot, .th, .thead, .tr: return
        default:
            reconstructFormatting(); _ = insertHTMLElement(t)
        }
    }

    mutating func inBodyEnd(_ t: JHTok) {
        let c = cat(t.tid)
        if c & JC.blockEnd != 0 {
            guard hasInScope(t.tid) else { return }
            generateImpliedEndTags(); popUntil(t.tid)
            return
        }
        if c & JC.heading != 0 {
            guard hasHeadingInScope() else { return }
            generateImpliedEndTags(); popUntilCat(JC.heading)
            return
        }
        if c & JC.formatting != 0 { adoptionAgency(t.tid, name: t.name); return }
        switch t.tid {
        case .template: inHeadMode(t)
        case .body:
            guard hasInScope(.body) else { return }
            mode = .afterBody
        case .html:
            guard hasInScope(.body) else { return }
            mode = .afterBody
            dispatch(t)
        case .form:
            if !templateOnStack {
                let node = formEl
                if let f = formEl { arena.release(f); formEl = nil }
                guard let n = node, hasNodeInScope(n) else { return }
                generateImpliedEndTags()
                if let i = stackIndex(of: n) { removeFromStack(at: i) }
            } else {
                guard hasInScope(.form) else { return }
                generateImpliedEndTags(); popUntil(.form)
            }
        case .p:
            if !hasInScope(.p, .button) { _ = insertSynthetic(.p) }
            closePElement()
        case .li:
            guard hasInScope(.li, .listItem) else { return }
            generateImpliedEndTags(except: .li); popUntil(.li)
        case .dd, .dt:
            guard hasInScope(t.tid) else { return }
            generateImpliedEndTags(except: t.tid); popUntil(t.tid)
        case .applet, .marquee, .object:
            guard hasInScope(t.tid) else { return }
            generateImpliedEndTags(); popUntil(t.tid); clearFormattingToMarker()
        case .br:
            var s = JHTok(kind: .startTag)
            s.tid = .br; s.name = lid(.br)
            inBodyStart(s)
        default:
            anyOtherEndTag(name: t.name, tid: t.tid)
        }
    }

    mutating func anyOtherEndTag(name: UInt32, tid: JHT) {
        var i = stack.count - 1
        while i >= 0 {
            let e = stack.p[i]
            if e.ns == JustNS.html && e.lname == name {
                generateImpliedEndTags(except: e.tid)
                while stack.count > i { popCurrent() }
                return
            }
            if isSpecial(e) { return }
            i -= 1
        }
    }

    // MARK: tables

    mutating func clearBackToTableContext() {
        while stack.count > 0 {
            let e = cur
            if e.ns == JustNS.html && (e.tid == .table || e.tid == .template || e.tid == .html) { return }
            popCurrent()
        }
    }

    mutating func clearBackToTableBodyContext() {
        while stack.count > 0 {
            let e = cur
            if e.ns == JustNS.html && (e.tid == .tbody || e.tid == .tfoot || e.tid == .thead || e.tid == .template || e.tid == .html) { return }
            popCurrent()
        }
    }

    mutating func clearBackToTableRowContext() {
        while stack.count > 0 {
            let e = cur
            if e.ns == JustNS.html && (e.tid == .tr || e.tid == .template || e.tid == .html) { return }
            popCurrent()
        }
    }

    mutating func tableAnythingElse(_ t: JHTok) {
        let saved = foster
        foster = true
        inBodyMode(t)
        foster = saved
    }

    mutating func inTableMode(_ t: JHTok) {
        switch t.kind {
        case .text:
            if stack.count > 0, cur.ns == JustNS.html, cat(cur.tid) & JC.tableCtx != 0 || cur.tid == .template {
                pending.count = 0; pendingWSOnly = true
                originalMode = mode
                reprocess(t, in: .inTableText)
            } else { tableAnythingElse(t) }
        case .comment: insertComment(t.text)
        case .doctype, .eof: return
        case .startTag:
            switch t.tid {
            case .caption:
                clearBackToTableContext(); afe.push(JHAFE(p: nil, tid: .unknown)); _ = insertHTMLElement(t); setTableMode(.inCaption)
            case .colgroup:
                clearBackToTableContext(); _ = insertHTMLElement(t); setTableMode(.inColumnGroup)
            case .col:
                clearBackToTableContext(); _ = insertSynthetic(.colgroup); setTableMode(.inColumnGroup); dispatch(t)
            case .tbody, .tfoot, .thead:
                clearBackToTableContext(); _ = insertHTMLElement(t); setTableMode(.inTableBody)
            case .td, .th, .tr:
                clearBackToTableContext(); _ = insertSynthetic(.tbody); setTableMode(.inTableBody); dispatch(t)
            case .table:
                guard hasInTableScope(.table) else { return }
                popUntil(.table); resetInsertionMode(); dispatch(t)
            case .style, .script, .template: inHeadMode(t)
            case .input:
                if hasHiddenType() { insertVoid(t) } else { tableAnythingElse(t) }
            case .form:
                if templateOnStack || formEl != nil { return }
                let n = insertHTMLElement(t)
                arena.retain(n.p); formEl = n.p
                popCurrent()
            default: tableAnythingElse(t)
            }
        case .endTag:
            switch t.tid {
            case .table:
                guard hasInTableScope(.table) else { return }
                popUntil(.table); resetInsertionMode()
            case .body, .caption, .col, .colgroup, .html, .tbody, .td, .tfoot, .th, .thead, .tr: return
            case .template: inHeadMode(t)
            default: tableAnythingElse(t)
            }
        }
    }

    mutating func flushPendingTableText() {
        if pending.count > 0 {
            let b = UnsafeBufferPointer(start: UnsafePointer(pending.p), count: pending.count)
            if pendingWSOnly { insertText(b) }
            else {
                let saved = foster
                foster = true
                reconstructFormatting()
                insertText(b)
                framesetOK = false
                foster = saved
            }
        }
        pending.count = 0; pendingWSOnly = true
    }

    mutating func inTableTextMode(_ t: JHTok) {
        if t.kind == .text {
            let b = withoutNUL(t.text)
            if b.count == 0 { return }
            if !allWS(b) { pendingWSOnly = false }
            pending.append(b.baseAddress!, b.count)
            return
        }
        flushPendingTableText()
        reprocess(t, in: originalMode)
    }

    mutating func closeCaption() {
        generateImpliedEndTags(); popUntil(.caption); clearFormattingToMarker()
    }

    mutating func inCaptionMode(_ t: JHTok) {
        switch t.kind {
        case .endTag where t.tid == .caption:
            guard hasInTableScope(.caption) else { return }
            closeCaption(); mode = .inTable
        case .startTag where cat(t.tid) & JC.tableStart != 0:
            guard hasInTableScope(.caption) else { return }
            closeCaption(); reprocess(t, in: .inTable)
        case .endTag where t.tid == .table:
            guard hasInTableScope(.caption) else { return }
            closeCaption(); reprocess(t, in: .inTable)
        case .endTag where t.tid == .body || t.tid == .col || t.tid == .colgroup || t.tid == .html || t.tid == .tbody
            || t.tid == .td || t.tid == .tfoot || t.tid == .th || t.tid == .thead || t.tid == .tr:
            return
        default: inBodyMode(t)
        }
    }

    mutating func inColumnGroupMode(_ t: JHTok) {
        switch t.kind {
        case .text:
            let k = leadingWS(t.text)
            if k > 0 { insertText(prefix(t.text, k)) }
            if k == t.text.count { return }
            columnGroupElse(textTok(slice(t.text, from: k)))
        case .comment: insertComment(t.text)
        case .doctype, .eof: return
        case .startTag:
            switch t.tid {
            case .html: inBodyMode(t)
            case .col: insertVoid(t)
            case .template: inHeadMode(t)
            default: columnGroupElse(t)
            }
        case .endTag:
            switch t.tid {
            case .colgroup:
                guard curIs(.colgroup) else { return }
                popCurrent(); mode = .inTable
            case .col: return
            case .template: inHeadMode(t)
            default: columnGroupElse(t)
            }
        }
    }

    mutating func columnGroupElse(_ t: JHTok) {
        guard curIs(.colgroup) else { return }
        popCurrent()
        reprocess(t, in: .inTable)
    }

    mutating func inTableBodyMode(_ t: JHTok) {
        switch t.kind {
        case .startTag:
            switch t.tid {
            case .tr:
                clearBackToTableBodyContext(); _ = insertHTMLElement(t); setTableMode(.inRow)
            case .th, .td:
                clearBackToTableBodyContext(); _ = insertSynthetic(.tr); reprocess(t, in: .inRow)
            case .caption, .col, .colgroup, .tbody, .tfoot, .thead:
                guard hasInTableScope(.tbody, .thead, .tfoot) else { return }
                clearBackToTableBodyContext(); popCurrent(); reprocess(t, in: .inTable)
            default: inTableMode(t)
            }
        case .endTag:
            switch t.tid {
            case .tbody, .tfoot, .thead:
                guard hasInTableScope(t.tid) else { return }
                clearBackToTableBodyContext(); popCurrent(); mode = .inTable
            case .table:
                guard hasInTableScope(.tbody, .thead, .tfoot) else { return }
                clearBackToTableBodyContext(); popCurrent(); reprocess(t, in: .inTable)
            case .body, .caption, .col, .colgroup, .html, .td, .th, .tr: return
            default: inTableMode(t)
            }
        default: inTableMode(t)
        }
    }

    mutating func inRowMode(_ t: JHTok) {
        switch t.kind {
        case .startTag:
            switch t.tid {
            case .th, .td:
                clearBackToTableRowContext(); _ = insertHTMLElement(t); setTableMode(.inCell)
                afe.push(JHAFE(p: nil, tid: .unknown))
            case .caption, .col, .colgroup, .tbody, .tfoot, .thead, .tr:
                guard hasInTableScope(.tr) else { return }
                clearBackToTableRowContext(); popCurrent(); reprocess(t, in: .inTableBody)
            default: inTableMode(t)
            }
        case .endTag:
            switch t.tid {
            case .tr:
                guard hasInTableScope(.tr) else { return }
                clearBackToTableRowContext(); popCurrent(); mode = .inTableBody
            case .table:
                guard hasInTableScope(.tr) else { return }
                clearBackToTableRowContext(); popCurrent(); reprocess(t, in: .inTableBody)
            case .tbody, .tfoot, .thead:
                guard hasInTableScope(t.tid), hasInTableScope(.tr) else { return }
                clearBackToTableRowContext(); popCurrent(); reprocess(t, in: .inTableBody)
            case .body, .caption, .col, .colgroup, .html, .td, .th: return
            default: inTableMode(t)
            }
        default: inTableMode(t)
        }
    }

    mutating func closeCell() {
        generateImpliedEndTags()
        while stack.count > 0 {
            let e = cur
            popCurrent()
            if e.ns == JustNS.html && (e.tid == .td || e.tid == .th) { break }
        }
        clearFormattingToMarker()
        mode = .inRow
    }

    mutating func inCellMode(_ t: JHTok) {
        switch t.kind {
        case .endTag where t.tid == .td || t.tid == .th:
            guard hasInTableScope(t.tid) else { return }
            generateImpliedEndTags(); popUntil(t.tid); clearFormattingToMarker(); mode = .inRow
        case .startTag where cat(t.tid) & JC.tableStart != 0:
            guard hasInTableScope(.td, .th) else { return }
            closeCell(); dispatch(t)
        case .endTag where t.tid == .body || t.tid == .caption || t.tid == .col || t.tid == .colgroup || t.tid == .html:
            return
        case .endTag where t.tid == .table || t.tid == .tbody || t.tid == .tfoot || t.tid == .thead || t.tid == .tr:
            guard hasInTableScope(t.tid) else { return }
            closeCell(); dispatch(t)
        default: inBodyMode(t)
        }
    }

    // MARK: select

    mutating func inSelectMode(_ t: JHTok) {
        switch t.kind {
        case .text:
            let b = withoutNUL(t.text)
            if b.count > 0 { reconstructFormatting(); insertText(b) }
        case .comment: insertComment(t.text)
        case .doctype, .eof: return
        case .startTag:
            switch t.tid {
            case .html: inBodyMode(t)
            case .option:
                if curIs(.option) { popCurrent() }
                reconstructFormatting()
                _ = insertHTMLElement(t)
            case .optgroup:
                if curIs(.option) { popCurrent() }
                if curIs(.optgroup) { popCurrent() }
                reconstructFormatting()
                _ = insertHTMLElement(t)
            case .hr:
                if curIs(.option) { popCurrent() }
                if curIs(.optgroup) { popCurrent() }
                insertVoid(t)
            case .select:
                guard hasInScope(.select) else { return }
                popUntil(.select); resetInsertionMode()
            case .input:
                guard hasInScope(.select) else { return }
                popUntil(.select); resetInsertionMode(); dispatch(t)
            case .script, .template: inHeadMode(t)
            default: inBodyMode(t)   // customizable select: other content is ordinary body content
            }
        case .endTag:
            switch t.tid {
            case .optgroup:
                if stack.count >= 2, isH(cur, .option), isH(stack.p[stack.count - 2], .optgroup) { popCurrent() }
                if curIs(.optgroup) { popCurrent() }
            case .option:
                if curIs(.option) { popCurrent() }
            case .select:
                guard hasInScope(.select) else { return }
                popUntil(.select); resetInsertionMode()
            case .template: inHeadMode(t)
            default:
                if cat(t.tid) & JC.formatting != 0 && t.tid != .nobr || t.tid == .nobr {
                    // a formatting element opened outside the select is not reachable from inside it
                    var fi: Int? = nil
                    var i = afe.count - 1
                    while i >= 0 {
                        if afe[i].p == nil { break }
                        if afe[i].tid == t.tid { fi = stackIndex(of: afe[i].p!); break }
                        i -= 1
                    }
                    var si = stack.count - 1
                    while si >= 0 && !isH(stack.p[si], .select) { si -= 1 }
                    if let f = fi, si >= 0, f < si { return }
                }
                inBodyMode(t)
            }
        }
    }

    mutating func inSelectInTableMode(_ t: JHTok) {
        switch t.kind {
        case .startTag where t.tid == .caption || t.tid == .table || t.tid == .tbody || t.tid == .tfoot
            || t.tid == .thead || t.tid == .tr || t.tid == .td || t.tid == .th:
            popUntil(.select); resetInsertionMode(); dispatch(t)
        case .endTag where t.tid == .caption || t.tid == .table || t.tid == .tbody || t.tid == .tfoot
            || t.tid == .thead || t.tid == .tr || t.tid == .td || t.tid == .th:
            guard hasInTableScope(t.tid) else { return }
            popUntil(.select); resetInsertionMode(); dispatch(t)
        default: inSelectMode(t)
        }
    }

    // MARK: template

    mutating func switchTemplateMode(_ m: JHMode, _ t: JHTok) {
        if templateModes.count > 0 { templateModes.count -= 1 }
        templateModes.push(m.rawValue)
        reprocess(t, in: m)
    }

    mutating func inTemplateMode(_ t: JHTok) {
        switch t.kind {
        case .text, .comment, .doctype: inBodyMode(t)
        case .eof: return
        case .startTag:
            switch t.tid {
            case .base, .basefont, .bgsound, .link, .meta, .noframes, .script, .style, .template, .title: inHeadMode(t)
            case .caption, .colgroup, .tbody, .tfoot, .thead: switchTemplateMode(.inTable, t)
            case .col: switchTemplateMode(.inColumnGroup, t)
            case .tr: switchTemplateMode(.inTableBody, t)
            case .td, .th: switchTemplateMode(.inRow, t)
            default: switchTemplateMode(.inBody, t)
            }
        case .endTag:
            if t.tid == .template { inHeadMode(t) }
        }
    }

    // MARK: after body, frameset

    mutating func afterBodyMode(_ t: JHTok) {
        switch t.kind {
        case .text:
            let k = leadingWS(t.text)
            if k > 0 { inBodyMode(textTok(prefix(t.text, k))) }
            if k == t.text.count { return }
            reprocess(textTok(slice(t.text, from: k)), in: .inBody)
        case .comment: insertComment(t.text, at: stack.p[0].p)
        case .doctype: return
        case .startTag where t.tid == .html: inBodyMode(t)
        case .endTag where t.tid == .html:
            if fragment { return }
            mode = .afterAfterBody
        default: reprocess(t, in: .inBody)
        }
    }

    mutating func insertWSOnly(_ b: UnsafeBufferPointer<UInt8>) {
        scratch.count = 0
        for c in b where isWS(c) { scratch.append(c) }
        if scratch.count > 0 { insertText(UnsafeBufferPointer(start: scratch.p, count: scratch.count)) }
    }

    mutating func inFramesetMode(_ t: JHTok) {
        switch t.kind {
        case .text: insertWSOnly(t.text)
        case .comment: insertComment(t.text)
        case .doctype, .eof: return
        case .startTag:
            switch t.tid {
            case .html: inBodyMode(t)
            case .frameset: _ = insertHTMLElement(t)
            case .frame: insertVoid(t)
            case .noframes: inHeadMode(t)
            default: return
            }
        case .endTag:
            guard t.tid == .frameset, stack.count > 0, !curIs(.html) else { return }
            popCurrent()
            if !fragment && !curIs(.frameset) { mode = .afterFrameset }
        }
    }

    mutating func afterFramesetMode(_ t: JHTok) {
        switch t.kind {
        case .text: insertWSOnly(t.text)
        case .comment: insertComment(t.text)
        case .startTag where t.tid == .html: inBodyMode(t)
        case .startTag where t.tid == .noframes: inHeadMode(t)
        case .endTag where t.tid == .html: mode = .afterAfterFrameset
        default: return
        }
    }

    mutating func afterAfterBodyMode(_ t: JHTok) {
        switch t.kind {
        case .comment: insertComment(t.text, at: rootParent)
        case .doctype: inBodyMode(t)
        case .text:
            let k = leadingWS(t.text)
            if k > 0 { inBodyMode(textTok(prefix(t.text, k))) }
            if k == t.text.count { return }
            reprocess(textTok(slice(t.text, from: k)), in: .inBody)
        case .startTag where t.tid == .html: inBodyMode(t)
        default: reprocess(t, in: .inBody)
        }
    }

    mutating func afterAfterFramesetMode(_ t: JHTok) {
        switch t.kind {
        case .comment: insertComment(t.text, at: rootParent)
        case .doctype: inBodyMode(t)
        case .text: insertWSOnlyInBody(t.text)
        case .startTag where t.tid == .html: inBodyMode(t)
        case .startTag where t.tid == .noframes: inHeadMode(t)
        default: return
        }
    }

    mutating func insertWSOnlyInBody(_ b: UnsafeBufferPointer<UInt8>) {
        scratch.count = 0
        for c in b where isWS(c) { scratch.append(c) }
        if scratch.count > 0 { inBodyMode(textTok(UnsafeBufferPointer(start: scratch.p, count: scratch.count))) }
    }

    // MARK: foreign content (§13.2.6.5)

    mutating func foreignContent(_ t: JHTok) {
        switch t.kind {
        case .doctype, .eof: return
        case .comment: insertComment(t.text)
        case .text:
            var b = t.text
            if let base = b.baseAddress, memchr(base, 0, b.count) != nil {
                scratch.count = 0
                for c in b {
                    if c == 0 { scratch.append(0xEF); scratch.append(0xBF); scratch.append(0xBD) } else { scratch.append(c) }
                }
                b = UnsafeBufferPointer(start: scratch.p, count: scratch.count)
            }
            guard b.count > 0 else { return }
            insertText(b)
            for c in t.text where !isWS(c) && c != 0 { framesetOK = false; break }
        case .startTag:
            var breakout = cat(t.tid) & JC.breakout != 0
            if t.tid == .font && t.attrs {
                for i in 0..<tk.token.attrCount {
                    let k = ent(tk.attr(i).nameAtom).attrKind
                    if k == JHA.color || k == JHA.face || k == JHA.size { breakout = true }
                }
            }
            if breakout {
                popForBreakout()
                process(t)
                return
            }
            guard let a = adjustedCurrent else { return }
            insertForeignElement(t, ns: a.ns)
        case .endTag:
            if t.tid == .br || t.tid == .p {
                popForBreakout()
                process(t)
                return
            }
            if t.tid == .script, stack.count > 0, cur.ns == JustNS.svg, cur.tid == .script {
                popCurrent(); return
            }
            var i = stack.count - 1
            guard i >= 0 else { return }
            while true {
                if i == 0 { return }
                if stack.p[i].lname == t.name {
                    while stack.count > i { popCurrent() }
                    return
                }
                i -= 1
                if stack.p[i].ns == JustNS.html { process(t); return }
            }
        }
    }

    mutating func popForBreakout() {
        while stack.count > 0 {
            let e = cur
            if e.ns == JustNS.html || isHTMLIntegrationPoint(e) || isMathTextIP(e) { return }
            popCurrent()
        }
    }
}
