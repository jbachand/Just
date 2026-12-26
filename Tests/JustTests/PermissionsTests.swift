// PermissionsTests — navigator.permissions (Page/Permissions.swift): query resolves a PermissionStatus whose state
// is the host's permission set entry ("prompt" by default); unknown names reject TypeError, names WebKit cannot query
// reject NotSupportedError.

import XCTest
@testable import Just

final class PermissionsTests: XCTestCase {
    func testQueryStatesAndErrors() {
        let page = PageHarness()
        page.ctx.window.permissionStates = ["geolocation": "granted", "camera": "denied"]
        page.run("""
            globalThis.out = [];
            const q = (d) => navigator.permissions.query(d).then(s => out.push(s.name + ':' + s.state + ':' +
                (s instanceof PermissionStatus) + ':' + (s instanceof EventTarget) + ':' + (s.onchange === null)),
                e => out.push(e.name));
            q({name: 'geolocation'}).then(() => q({name: 'camera'})).then(() => q({name: 'microphone'}))
                .then(() => q({name: 'nope'})).then(() => q({name: 'midi'})).then(() => q({}));
            """)
        page.settle()
        let r = page.check("""
            navigator.permissions === navigator.permissions && navigator.permissions instanceof Permissions
                && out.join('|') === 'geolocation:granted:true:true:true|camera:denied:true:true:true|microphone:prompt:true:true:true|TypeError|NotSupportedError|TypeError'
                || out.join('|')
            """)
        XCTAssertTrue(r.ok, r.detail)
    }
}
