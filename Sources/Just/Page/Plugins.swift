// Page/Plugins.swift — PLUGINS: navigator.plugins / navigator.mimeTypes (dom-plugins.idl) as HTML §8.9.1.6 "PDF
// viewer support" and WebKit give them: when pdfViewerEnabled, five Plugin objects ("PDF Viewer", "Chrome PDF
// Viewer", "Chromium PDF Viewer", "Microsoft Edge PDF Viewer", "WebKit built-in PDF"; description "Portable Document
// Format", filename "internal-pdf-viewer") and two MimeType objects (application/pdf, text/pdf; suffixes "pdf") that
// every plugin shares, each MimeType's enabledPlugin being the first plugin. Else both lists are empty. The objects
// are made once per window ([SameObject]) and live with it. JUST_PLUGINS_LEGACY=1 = none of these interfaces.

import Foundation

nonisolated let justPluginsLegacy = ProcessInfo.processInfo.environment["JUST_PLUGINS_LEGACY"] == "1"
nonisolated let justPluginInterfaceNames: [String] = ["PluginArray", "MimeTypeArray", "Plugin", "MimeType"]

nonisolated let justPDFPluginNames = [
    "PDF Viewer", "Chrome PDF Viewer", "Chromium PDF Viewer", "Microsoft Edge PDF Viewer", "WebKit built-in PDF",
]
nonisolated let justPDFMimeTypes = ["application/pdf", "text/pdf"]
nonisolated private let justPDFDescription = "Portable Document Format"

/// A list of wrappers (owned), visited by the cycle collector.
nonisolated class JustPluginListImpl: JustWrapperImpl {
    final var items: [JustValue] = []
    final var names: [String] = []
    override func release(_ h: JustHeapPtr) {
        for v in items { justFree(h, v) }
        items = []
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        for v in items { justVisitValue(visit, ctx, v) }
    }
    final func item(_ i: UInt32) -> JustValue { Int(i) < items.count ? justDupped(items[Int(i)]) : .null }
    final func named(_ name: String) -> JustValue {
        guard let i = names.firstIndex(of: name) else { return .null }
        return justDupped(items[i])
    }
}
nonisolated final class JustPluginArrayImpl: JustPluginListImpl {}
nonisolated final class JustMimeTypeArrayImpl: JustPluginListImpl {}
nonisolated final class JustPluginImpl: JustPluginListImpl {
    let name: String
    init(name: String) { self.name = name }
}
nonisolated final class JustMimeTypeImpl: JustWrapperImpl {
    let type: String
    var plugin: JustValue = .null
    init(type: String) { self.type = type }
    override func release(_ h: JustHeapPtr) { justFree(h, plugin); plugin = .null }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) { justVisitValue(visit, ctx, plugin) }
}

/// Builds the window's PluginArray and MimeTypeArray (both owned by the window from then on).
nonisolated private func justMakePluginLists(_ h: JustHeapPtr, _ w: JustHostWindow) -> Bool {
    let plugins = JustPluginArrayImpl(), mimes = JustMimeTypeArrayImpl()
    if w.navigator.pdfViewerEnabled {
        var mimeImpls: [JustMimeTypeImpl] = []
        for type in justPDFMimeTypes {
            let m = JustMimeTypeImpl(type: type)
            let v = justImplNewWrapper(h, "MimeType", m)
            if v.isException { return false }
            mimes.items.append(v); mimes.names.append(type); mimeImpls.append(m)
        }
        for name in justPDFPluginNames {
            let p = JustPluginImpl(name: name)
            p.items = mimes.items.map { justDupped($0) }
            p.names = justPDFMimeTypes
            let v = justImplNewWrapper(h, "Plugin", p)
            if v.isException { return false }
            plugins.items.append(v); plugins.names.append(name)
        }
        for m in mimeImpls { m.plugin = justDupped(plugins.items[0]) }
    }
    let pa = justImplNewWrapper(h, "PluginArray", plugins)
    if pa.isException { return false }
    let ma = justImplNewWrapper(h, "MimeTypeArray", mimes)
    if ma.isException { justFree(h, pa); return false }
    w.pluginArray = pa.bits
    w.mimeTypeArray = ma.bits
    return true
}

nonisolated func justImpl_Navigator_get_plugins(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let w = justHostWindowOf(h, o)
    if !JustValue(bits: w.pluginArray).isObj, !justMakePluginLists(h, w) { return .exception }
    return justDupped(JustValue(bits: w.pluginArray))
}
nonisolated func justImpl_Navigator_get_mimeTypes(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let w = justHostWindowOf(h, o)
    if !JustValue(bits: w.mimeTypeArray).isObj, !justMakePluginLists(h, w) { return .exception }
    return justDupped(JustValue(bits: w.mimeTypeArray))
}

@inline(__always) nonisolated private func list(_ o: UnsafeMutablePointer<JustObject>) -> JustPluginListImpl {
    justImplOf(o, JustPluginListImpl.self)
}
nonisolated private func justPluginNamedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ atom: JustAtom) -> JustValue {
    let v = list(o).named(justAtomToSwiftString(h, atom))
    return v.isNull ? .uninitialized : v
}
nonisolated private func justPluginNamedKeys(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ out: UnsafeMutablePointer<JustValueList>) -> Int32 {
    for s in list(o).names { justListAppend(h, &out.pointee, justNewString(h, s)) }
    return 1
}
nonisolated private func justPluginIndexedGet(_ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue {
    let v = list(o).item(i)
    return v.isNull ? .uninitialized : v
}

// PluginArray
nonisolated func justImpl_PluginArray_refresh(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) {}
nonisolated func justImpl_PluginArray_get_length(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(list(o).items.count) }
nonisolated func justImpl_PluginArray_item(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue { list(o).item(i) }
nonisolated func justImpl_PluginArray_namedItem(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ n: JustValue) -> JustValue { list(o).named(justDOMStr(h, n)) }
nonisolated func justImpl_PluginArray_indexedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue { justPluginIndexedGet(o, i) }
nonisolated func justImpl_PluginArray_indexedLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(list(o).items.count) }
nonisolated func justImpl_PluginArray_namedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> JustValue { justPluginNamedGet(h, o, a) }
nonisolated func justImpl_PluginArray_namedKeys(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ l: UnsafeMutablePointer<JustValueList>) -> Int32 { justPluginNamedKeys(h, o, l) }

// MimeTypeArray
nonisolated func justImpl_MimeTypeArray_get_length(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(list(o).items.count) }
nonisolated func justImpl_MimeTypeArray_item(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue { list(o).item(i) }
nonisolated func justImpl_MimeTypeArray_namedItem(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ n: JustValue) -> JustValue { list(o).named(justDOMStr(h, n)) }
nonisolated func justImpl_MimeTypeArray_indexedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue { justPluginIndexedGet(o, i) }
nonisolated func justImpl_MimeTypeArray_indexedLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(list(o).items.count) }
nonisolated func justImpl_MimeTypeArray_namedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> JustValue { justPluginNamedGet(h, o, a) }
nonisolated func justImpl_MimeTypeArray_namedKeys(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ l: UnsafeMutablePointer<JustValueList>) -> Int32 { justPluginNamedKeys(h, o, l) }

// Plugin
nonisolated func justImpl_Plugin_get_name(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justImplOf(o, JustPluginImpl.self).name) }
nonisolated func justImpl_Plugin_get_description(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justPDFDescription) }
nonisolated func justImpl_Plugin_get_filename(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, "internal-pdf-viewer") }
nonisolated func justImpl_Plugin_get_length(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(list(o).items.count) }
nonisolated func justImpl_Plugin_item(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue { list(o).item(i) }
nonisolated func justImpl_Plugin_namedItem(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ n: JustValue) -> JustValue { list(o).named(justDOMStr(h, n)) }
nonisolated func justImpl_Plugin_indexedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue { justPluginIndexedGet(o, i) }
nonisolated func justImpl_Plugin_indexedLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(list(o).items.count) }
nonisolated func justImpl_Plugin_namedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ a: JustAtom) -> JustValue { justPluginNamedGet(h, o, a) }
nonisolated func justImpl_Plugin_namedKeys(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ l: UnsafeMutablePointer<JustValueList>) -> Int32 { justPluginNamedKeys(h, o, l) }

// MimeType
nonisolated func justImpl_MimeType_get_type(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justImplOf(o, JustMimeTypeImpl.self).type) }
nonisolated func justImpl_MimeType_get_description(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justPDFDescription) }
nonisolated func justImpl_MimeType_get_suffixes(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, "pdf") }
nonisolated func justImpl_MimeType_get_enabledPlugin(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(justImplOf(o, JustMimeTypeImpl.self).plugin) }
