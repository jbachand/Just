// Document.domain / Document.referrer (HTML §7.5.2 "relaxing the same-origin restriction", §3.1.3).

import Foundation

/// The host of the document's origin: the window's URL, or the embedder's for an about:blank / srcdoc frame. nil: a
/// document without a window, or an origin without a host (file:, data:).
nonisolated private func justDocumentOriginHost(_ window: JustHostWindow) -> String? {
    let own = window.url
    let address = own == "about:blank" || own == "about:srcdoc" ? window.frameEmbedding?.cookieURL ?? own : own
    guard let u = WHATWGURL.parse(address, base: nil as WHATWGURL?) else { return nil }
    let host = u.hostnameGetter
    return host.isEmpty ? nil : host
}

nonisolated private func justDocumentWindow(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustHostWindow? {
    justDOMEventRealm(h, for: justDOMN(object)).flatMap { justHostStateIfAny($0)?.window }
}

nonisolated func justImpl_Document_get_domain(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let w = justDocumentWindow(h, object) else { return justNewStringASCII(h, "") }
    return justNewString(h, w.effectiveDomain ?? justDocumentOriginHost(w) ?? "")
}

/// Only the document's own domain or a registrable parent of it; anything else is a SecurityError.
nonisolated func justImpl_Document_set_domain(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    let given = justDOMStr(h, value).lowercased()
    guard let w = justDocumentWindow(h, object), let host = w.effectiveDomain ?? justDocumentOriginHost(w), !given.isEmpty,
          given == host || (JustCookieParsing.domainMatches(host, given) && !JustCookieParsing.isPublicSuffix(given)) else {
        _ = justThrowDOMException(h, "SecurityError", "The operation is insecure.")
        return
    }
    w.effectiveDomain = given
}

nonisolated func justImpl_Document_get_referrer(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justDocumentWindow(h, object)?.referrer ?? "")
}
