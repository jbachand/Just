// Page/Navigator.swift — BRG-19: Navigator, Screen, BarProp (window.idl) from the host's JustNavigatorProfile /
// JustScreen. Values as the app's JeffJS `navigatorPolyfill` reports them (appVersion = UA without "Mozilla/",
// product "Gecko", productSub "20030107", hardwareConcurrency 4 below 8 cores else 8, javaEnabled() false).

import Foundation

@inline(__always) nonisolated func justNav(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustNavigatorProfile {
    justHostWindowOf(h, p0).navigator
}

nonisolated func justImpl_Navigator_javaEnabled(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool { false }
nonisolated func justImpl_Navigator_get_standalone(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool { justNav(h, p0).standalone }
nonisolated func justImpl_Navigator_get_hardwareConcurrency(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt64 { justNav(h, p0).hardwareConcurrency }
nonisolated func justImpl_Navigator_get_webdriver(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool { justNav(h, p0).webdriver }
nonisolated func justImpl_Navigator_get_maxTouchPoints(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { justNav(h, p0).maxTouchPoints }
nonisolated func justImpl_Navigator_get_cookieEnabled(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool { justNav(h, p0).cookieEnabled }
nonisolated func justImpl_Navigator_get_onLine(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool { justNav(h, p0).onLine }
nonisolated func justImpl_Navigator_get_pdfViewerEnabled(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool { justNav(h, p0).pdfViewerEnabled }
nonisolated func justImpl_Navigator_get_appCodeName(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justNav(h, p0).appCodeName) }
nonisolated func justImpl_Navigator_get_appName(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justNav(h, p0).appName) }
nonisolated func justImpl_Navigator_get_appVersion(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justNav(h, p0).appVersion) }
nonisolated func justImpl_Navigator_get_platform(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justNav(h, p0).platform) }
nonisolated func justImpl_Navigator_get_product(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justNav(h, p0).product) }
nonisolated func justImpl_Navigator_get_productSub(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justNav(h, p0).productSub) }
nonisolated func justImpl_Navigator_get_userAgent(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justNav(h, p0).userAgent) }
nonisolated func justImpl_Navigator_get_vendor(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justNav(h, p0).vendor) }
nonisolated func justImpl_Navigator_get_vendorSub(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justNav(h, p0).vendorSub) }
nonisolated func justImpl_Navigator_get_language(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justNav(h, p0).language) }

/// A frozen array of the profile's languages; the same object while the list is unchanged (HTML: "the same object
/// as the previous call unless the language list changed").
nonisolated func justImpl_Navigator_get_languages(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustValue {
    let w = justHostWindowOf(h, p0)
    let langs = w.navigator.languages
    if JustValue(bits: w.languagesArray).isObj && w.languagesSource == langs { return justDupped(JustValue(bits: w.languagesArray)) }
    justFree(h, JustValue(bits: w.languagesArray))
    var vals = langs.map { justNewString(h, $0) }
    let a = vals.withUnsafeMutableBufferPointer { justNewArrayFrom(h, $0.baseAddress!, $0.count, consume: true) }
    vals.removeAll()
    if a.isObj { _ = justSetIntegrity(h, a.objPtr, .frozen) }
    w.languagesArray = justDupped(a).bits
    w.languagesSource = langs
    return a
}

// MARK: - Screen

@inline(__always) nonisolated func justScr(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> JustScreen {
    justHostWindowOf(h, p0).screen
}
nonisolated func justImpl_Screen_get_height(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(clamping: justScr(h, p0).height) }
nonisolated func justImpl_Screen_get_width(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(clamping: justScr(h, p0).width) }
nonisolated func justImpl_Screen_get_colorDepth(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 { justScr(h, p0).colorDepth }
nonisolated func justImpl_Screen_get_pixelDepth(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> UInt32 { justScr(h, p0).pixelDepth }
nonisolated func justImpl_Screen_get_availLeft(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(clamping: justScr(h, p0).availLeft) }
nonisolated func justImpl_Screen_get_availTop(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(clamping: justScr(h, p0).availTop) }
nonisolated func justImpl_Screen_get_availHeight(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(clamping: justScr(h, p0).availHeight) }
nonisolated func justImpl_Screen_get_availWidth(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Int32 { Int32(clamping: justScr(h, p0).availWidth) }

// MARK: - BarProp (a top-level browsing context's bars are visible)

nonisolated func justImpl_BarProp_get_visible(_ h: JustHeapPtr, _ p0: UnsafeMutablePointer<JustObject>) -> Bool { true }
