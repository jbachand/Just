// Page/Permissions.swift — the Permissions API (dom-permissions.idl): `navigator.permissions.query(descriptor)` resolves
// a new PermissionStatus whose state comes from the host's permission set (`JustHostWindow.permissionStates`, default
// "prompt"). Names: WebKit's PermissionName enum; a name WebKit cannot query on iOS rejects NotSupportedError, a value
// outside the enum (or a missing name) rejects TypeError, as JSC's dictionary conversion does.
// `JUST_PERMISSIONS_LEGACY=1` = no Permissions / PermissionStatus interfaces and no `navigator.permissions`.

import Foundation

nonisolated let justPermissionsLegacy = ProcessInfo.processInfo.environment["JUST_PERMISSIONS_LEGACY"] == "1"

/// WebKit's PermissionName values.
nonisolated private let justPermissionNames: Set<String> = [
    "accelerometer", "background-fetch", "bluetooth", "camera", "display-capture", "geolocation", "gyroscope",
    "magnetometer", "microphone", "midi", "nfc", "notifications", "push", "screen-wake-lock", "speaker-selection",
    "storage-access",
]
/// The ones a query answers (the others reject NotSupportedError).
nonisolated private let justPermissionQueryable: Set<String> = [
    "camera", "geolocation", "microphone", "notifications", "push", "screen-wake-lock", "storage-access",
]

nonisolated final class JustPermissionsImpl: JustWrapperImpl {}

nonisolated final class JustPermissionStatusImpl: JustEventTargetImpl {
    let name: String
    var state: String
    init(name: String, state: String) { self.name = name; self.state = state }
}

nonisolated func justImpl_Navigator_get_permissions(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justImplNewWrapper(h, "Permissions", JustPermissionsImpl())
}

nonisolated func justImpl_Permissions_query(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ desc: JustValue) -> JustValue {
    guard desc.isObj else { return justThrow(h, .typeError, "Type error") }
    let nv = justGetV(h, desc, justStaticAtom(h, "name"))
    if nv.isException { return nv }
    defer { justFree(h, nv) }
    if nv.isUndefined {
        return justThrow(h, .typeError, "Member PermissionDescriptor.name is required and must be an instance of PermissionName")
    }
    guard let name = justToSwiftString(h, nv) else { return .exception }
    guard justPermissionNames.contains(name) else { return justThrow(h, .typeError, "Type error") }
    guard justPermissionQueryable.contains(name) else { return justThrowDOMException(h, "NotSupportedError", nil) }
    let raw = justHostWindow(h.pointee.realm).permissionStates[name] ?? "prompt"
    let state = ["granted", "denied", "prompt"].contains(raw) ? raw : "prompt"
    let status = justImplNewWrapper(h, "PermissionStatus", JustPermissionStatusImpl(name: name, state: state))
    if status.isException { return status }
    defer { justFree(h, status) }
    return justPromiseResolve(h, status)
}

nonisolated func justImpl_PermissionStatus_get_state(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justImplOf(o, JustPermissionStatusImpl.self).state)
}
nonisolated func justImpl_PermissionStatus_get_name(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justImplOf(o, JustPermissionStatusImpl.self).name)
}
nonisolated func justImpl_PermissionStatus_get_onchange(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justEventHandlerGet(h, justImplOf(o, JustPermissionStatusImpl.self), "change")
}
nonisolated func justImpl_PermissionStatus_set_onchange(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    justEventHandlerSet(h, justImplOf(o, JustPermissionStatusImpl.self), "change", v)
}
