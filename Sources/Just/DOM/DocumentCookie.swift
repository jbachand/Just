// Document.cookie uses the same per-realm cookie jar as fetch and XMLHttpRequest.

import Foundation

nonisolated private func justDocumentCookieAccess(_ h: JustHeapPtr, _ document: JustHostNode) -> (JustCookieJar, URL)? {
    guard let realm = justDOMEventRealm(h, for: document), let state = justHostStateIfAny(realm) else { return nil }
    let windowURL = state.window?.url
    let address = state.window?.frameEmbedding?.cookieURL
        ?? windowURL.flatMap { $0 == "about:blank" ? nil : $0 } ?? document.justURL
    guard let parsed = JustNetURL(address), parsed.scheme == "http" || parsed.scheme == "https",
          let origin = JustRequestHeaders.serializedOrigin(parsed), let url = URL(string: address) else { return nil }
    if let explicit = state.fetch?.settings.origin,
       JustNetURL(explicit).flatMap(JustRequestHeaders.serializedOrigin) != origin {
        justThrowDOMException(h, "SecurityError", "The operation is insecure.")
        return nil
    }
    guard let jar = state.fetch?.settings.cookieJar else { return nil }
    return (jar, url)
}

nonisolated func justImpl_Document_get_cookie(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let (jar, url) = justDocumentCookieAccess(h, justDOMN(object)) else {
        return justHasException(h) ? .exception : justNewStringASCII(h, "")
    }
    return justNewString(h, jar.documentCookie(for: url))
}

nonisolated func justImpl_Document_set_cookie(_ h: JustHeapPtr, _ object: UnsafeMutablePointer<JustObject>, _ value: JustValue) {
    guard let (jar, url) = justDocumentCookieAccess(h, justDOMN(object)) else { return }
    jar.setDocumentCookie(justDOMStr(h, value), for: url)
}
