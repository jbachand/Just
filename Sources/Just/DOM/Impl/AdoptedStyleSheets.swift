import Foundation

nonisolated public struct JustAdoptedSheetSnapshot: Sendable {
    public let rules: [String]
    public let baseURL: String?
    public let media: String
}

nonisolated extension JustContext {
    public var adoptedStyleSheetsDidChange: ((JustHostNode, [JustAdoptedSheetSnapshot]) -> Void)? {
        get { justHostStateIfAny(realm)?.page?.adoptedStyleSheetsHook }
        set { withRealm { justDOMPage(h).adoptedStyleSheetsHook = newValue } }
    }
}

nonisolated final class JustAdoptedSheetList {
    weak var root: JustHostNode?
    let document: JustHostNode?
    let array: JustObjPtr
    let proxy: JustValue

    init(root: JustHostNode, array: JustObjPtr, proxy: JustValue) {
        self.root = root
        document = justDOMDocumentOf(root)
        self.array = array
        self.proxy = proxy
    }
}

nonisolated func justImpl_CSSStyleSheet_constructor(
    _ h: JustHeapPtr, _ newTarget: JustValue, _ options: JustIDLDict_CSSStyleSheetInit
) -> JustValue {
    guard let document = justDOMPage(h).document else { return justThrowDOMException(h, "NotAllowedError") }
    let base = document.justBaseURL
    let url: String?
    if options.baseURL.isNull {
        url = base
    } else {
        guard let resolved = WHATWGURL.parse(justDOMStr(h, options.baseURL), base: base)
        else { return justThrowDOMException(h, "NotAllowedError") }
        url = resolved.href
    }
    let sheet = JustInlineStyleSheet(document: document, baseURL: url,
                                     media: justDOMStr(h, options.media), disabled: options.disabled)
    return justImplNewWrapper(h, "CSSStyleSheet", sheet, newTarget: newTarget)
}

nonisolated private func justReplaceConstructedSheet(_ h: JustHeapPtr, _ sheet: JustInlineStyleSheet, _ text: JustValue) {
    sheet.rules = justSplitCSSRules(justDOMStr(h, text)).rules.filter { !justCSSRuleIsImport($0) }.map(JustInlineCSSRule.init)
    justAdoptedStyleSheetChanged(h, sheet)
}

nonisolated func justImpl_CSSStyleSheet_replaceSync(_ h: JustHeapPtr, _ object: JustObjPtr, _ text: JustValue) {
    let sheet = justImplOf(object, JustInlineStyleSheet.self)
    guard sheet.constructorDocument != nil, !sheet.replacing else { justThrowDOMException(h, "NotAllowedError"); return }
    justReplaceConstructedSheet(h, sheet, text)
}

nonisolated private let justFinishConstructedSheetReplacement: JustHostJobFn = { hp, promise, sheetValue, text in
    let h = justHeap(hp)
    let value = JustValue(bits: sheetValue)
    let sheet = justImplOf(value.objPtr, JustInlineStyleSheet.self)
    justReplaceConstructedSheet(h, sheet, JustValue(bits: text))
    sheet.replacing = false
    justPromiseResolveWith(h, JustValue(bits: promise).objPtr, value)
}

nonisolated func justImpl_CSSStyleSheet_replace(_ h: JustHeapPtr, _ object: JustObjPtr, _ text: JustValue) -> JustValue {
    let promise = justNewPromiseValue(h)
    guard promise.isObj else { return promise }
    let sheet = justImplOf(object, JustInlineStyleSheet.self)
    guard sheet.constructorDocument != nil, !sheet.replacing else {
        justThrowDOMException(h, "NotAllowedError")
        justPromiseSettleAndTrigger(h, promise.objPtr, rejected: true, value: justTakeException(h))
        return promise
    }
    sheet.replacing = true
    justEnqueueHostJob(h, justFinishConstructedSheetReplacement, justDupped(promise),
                       justDupped(.obj(object)), justDupped(text))
    return promise
}

nonisolated private func justExistingAdoptedSheets(_ h: JustHeapPtr, _ root: JustHostNode) -> JustAdoptedSheetList? {
    for index in 0..<256 {
        guard let realm = h.pointee.realms[index], let page = justHostStateIfAny(realm)?.page else { continue }
        if let list = page.adoptedStyleSheets.values.first(where: { $0.root === root }) { return list }
    }
    return nil
}

nonisolated private func justAdoptedRootRealm(_ h: JustHeapPtr, _ root: JustHostNode) -> JustRealmPtr? {
    guard let document = justDOMDocumentOf(root) else { return nil }
    if justHostStateIfAny(h.pointee.realm)?.page?.document === document { return h.pointee.realm }
    for index in 0..<256 {
        if let realm = h.pointee.realms[index], justHostStateIfAny(realm)?.page?.document === document {
            return realm
        }
    }
    return nil
}

nonisolated private func justAdoptedSheets(_ h: JustHeapPtr, _ root: JustHostNode) -> JustAdoptedSheetList? {
    if let list = justExistingAdoptedSheets(h, root) { return list }
    let caller = h.pointee.realm
    if let owner = justAdoptedRootRealm(h, root), owner != caller { justEnterRealm(h, owner) }
    defer { if h.pointee.realm != caller { justEnterRealm(h, caller) } }
    let page = justDOMPage(h)
    for (key, list) in page.adoptedStyleSheets where list.root == nil && list.proxy.objPtr.pointee.rc == 1 {
        page.adoptedStyleSheets.removeValue(forKey: key)
        justFree(h, list.proxy)
    }
    let target = justNewArray(h, capacity: 0)
    guard target.isObj else { return nil }
    defer { justFree(h, target) }
    let handler = justNewObject(h, proto: nil)
    defer { justFree(h, .obj(handler)) }
    for (name, length, kind) in [("set", 4, 0), ("defineProperty", 3, 1), ("deleteProperty", 2, 2),
                                  ("preventExtensions", 1, 3)] {
        guard justDefineNative(h, handler, justAtom(h, name), justAdoptedSheetTrap, length: length, magic: Int16(kind)) > 0
        else { return nil }
    }
    let proxy = justProxyCreate(h, target, .obj(handler))
    guard proxy.isObj else { return nil }
    let list = JustAdoptedSheetList(root: root, array: target.objPtr, proxy: proxy)
    page.adoptedStyleSheets[target.bits] = list
    return list
}

nonisolated private func justCheckSheetAdoption(_ h: JustHeapPtr, _ list: JustAdoptedSheetList, _ value: JustValue) -> Bool {
    guard let sheet = justImplIfIs(h, value, "CSSStyleSheet", JustInlineStyleSheet.self) else {
        _ = justThrow(h, .typeError, "Value is not a CSSStyleSheet")
        return false
    }
    let document = list.root.flatMap(justDOMDocumentOf) ?? list.document
    guard let owner = sheet.constructorDocument, owner === document else {
        justThrowDOMException(h, "NotAllowedError")
        return false
    }
    return true
}

nonisolated private func justPublishAdoptedSheets(_ h: JustHeapPtr, _ list: JustAdoptedSheetList) {
    guard let root = list.root, let document = justDOMDocumentOf(root) else { return }
    let ownerHook = justAdoptedRootRealm(h, root).flatMap { justHostStateIfAny($0)?.page?.adoptedStyleSheetsHook }
    guard let hook = ownerHook ?? justDOMPage(h).adoptedStyleSheetsHook else { return }
    var sheets: [JustAdoptedSheetSnapshot] = []
    for index in 0..<justArrayGetLength(list.array) {
        let value = justGet(h, list.array, justIndexAtom(h, index))
        if let sheet = justImplIfIs(h, value, "CSSStyleSheet", JustInlineStyleSheet.self),
           sheet.constructorDocument === document, !sheet.disabled {
            sheets.append(JustAdoptedSheetSnapshot(rules: sheet.rules.map(\.text), baseURL: sheet.baseURL, media: sheet.media))
        }
        justFree(h, value)
    }
    hook(root, sheets)
}

nonisolated func justAdoptedStyleSheetChanged(_ h: JustHeapPtr, _ sheet: JustInlineStyleSheet) {
    guard let object = sheet.obj else { return }
    for index in 0..<256 {
        guard let realm = h.pointee.realms[index], let page = justHostStateIfAny(realm)?.page else { continue }
        for list in page.adoptedStyleSheets.values {
            for slot in 0..<justArrayGetLength(list.array) {
                let value = justGet(h, list.array, justIndexAtom(h, slot))
                let matches = value.isObj && value.objPtr == object
                justFree(h, value)
                if matches { justPublishAdoptedSheets(h, list); break }
            }
        }
    }
}

nonisolated func justClearAdoptedCSSOnDocumentChange(_ h: JustHeapPtr, _ node: JustHostNode) {
    for index in 0..<256 {
        guard let realm = h.pointee.realms[index], let page = justHostStateIfAny(realm)?.page else { continue }
        for list in page.adoptedStyleSheets.values {
            guard let root = list.root, root.justShadowHost != nil, justArrayGetLength(list.array) > 0,
                  justDOMIsInclusiveAncestor(node, of: root, includingShadowHosts: true) else { continue }
            _ = justArraySetLength(h, list.array, 0)
            justPublishAdoptedSheets(h, list)
        }
    }
}

nonisolated private func justAdoptedStylesGetter(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustValue {
    guard let list = justAdoptedSheets(h, justDOMN(object)) else { return .exception }
    return justDupped(list.proxy)
}

nonisolated private func justAdoptedStylesSetter(_ h: JustHeapPtr, _ object: JustObjPtr, _ value: JustValue) {
    let root = justDOMN(object)
    guard let list = justAdoptedSheets(h, root) else { return }
    var sequence = JustValueList(ptr: nil, count: 0, cap: 0)
    defer { justListFree(h, &sequence) }
    guard justIDLToSequence(h, value, &sequence) else { return }
    for item in UnsafeBufferPointer(start: sequence.ptr, count: sequence.count) where !justCheckSheetAdoption(h, list, item) {
        return
    }
    guard justElemReserve(h, list.array, sequence.count) else {
        _ = justThrow(h, .rangeError, "Adopted style sheet list is too large")
        return
    }
    _ = justArraySetLength(h, list.array, 0)
    for item in UnsafeBufferPointer(start: sequence.ptr, count: sequence.count) {
        if justArrayPush(h, list.array, justDupped(item)) < 0 { return }
    }
    justPublishAdoptedSheets(h, list)
}

nonisolated func justImpl_Document_get_adoptedStyleSheets(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustValue {
    justAdoptedStylesGetter(h, object)
}
nonisolated func justImpl_Document_set_adoptedStyleSheets(_ h: JustHeapPtr, _ object: JustObjPtr, _ value: JustValue) {
    justAdoptedStylesSetter(h, object, value)
}
nonisolated func justImpl_ShadowRoot_get_adoptedStyleSheets(_ h: JustHeapPtr, _ object: JustObjPtr) -> JustValue {
    justAdoptedStylesGetter(h, object)
}
nonisolated func justImpl_ShadowRoot_set_adoptedStyleSheets(_ h: JustHeapPtr, _ object: JustObjPtr, _ value: JustValue) {
    justAdoptedStylesSetter(h, object, value)
}

nonisolated private let justAdoptedSheetTrap: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    let operation = justMagic(callee)
    if operation == 3 { return JustValue.falseValue.bits }
    let target = justArg(argv, argc, 0).objPtr
    let key = justToPropertyKey(h, justArg(argv, argc, 1))
    let position = justElemIndexOf(h, key)
    let page = justDOMPage(h)
    guard let list = page.adoptedStyleSheets[JustValue.obj(target).bits] else {
        return JustValue.falseValue.bits
    }
    let length = justArrayGetLength(target)
    func update(_ value: JustValue) -> UInt64 {
        let changed: Int32
        if let position {
            guard position <= length else { return JustValue.falseValue.bits }
            guard justCheckSheetAdoption(h, list, value) else { return JustValue.exception.bits }
            changed = justDefineValue(h, target, key, justDupped(value), flags: JP.cwe)
        } else {
            guard let converted = justToUint32(h, value), let number = justToNumber(h, value) else { return JustValue.exception.bits }
            guard Double(converted) == number else { return justThrow(h, .rangeError, "Invalid array length").bits }
            let currentLength = justArrayGetLength(target)
            guard converted <= currentLength else { return JustValue.falseValue.bits }
            if converted == currentLength { return JustValue.trueValue.bits }
            changed = justArraySetLength(h, target, converted)
        }
        if changed > 0 { justPublishAdoptedSheets(h, list) }
        return justAdoptedTrapResult(changed)
    }
    switch operation {
    case 0:
        let value = justArg(argv, argc, 2)
        if position != nil || key == JA.length { return update(value) }
        return justAdoptedTrapResult(justSetWithReceiver(h, target, key, justDupped(value),
                                                         receiver: justArg(argv, argc, 3), flags: 0))
    case 1:
        var descriptor = JustPropDesc()
        guard justToPropDesc(h, justArg(argv, argc, 2), &descriptor) else { return JustValue.exception.bits }
        defer { justFreePropDesc(h, &descriptor) }
        if position == nil && key != JA.length {
            return justAdoptedTrapResult(justDefine(h, target, key, &descriptor, flags: 0))
        }
        let flags = descriptor.flags
        if flags & (JP.hasGet | JP.hasSet) != 0 || flags & (JP.hasWritable | JP.writable) == JP.hasWritable {
            return JustValue.falseValue.bits
        }
        if key == JA.length {
            if flags & (JP.configurable | JP.enumerable) != 0 { return JustValue.falseValue.bits }
        } else {
            if flags & (JP.hasConfigurable | JP.configurable) == JP.hasConfigurable ||
               flags & (JP.hasEnumerable | JP.enumerable) == JP.hasEnumerable { return JustValue.falseValue.bits }
        }
        return flags & JP.hasValue != 0 ? update(descriptor.value) : JustValue.trueValue.bits
    default:
        if key == JA.length { return JustValue.falseValue.bits }
        guard let position else { return justAdoptedTrapResult(justDelete(h, target, key)) }
        guard length > 0, position == length - 1 else { return JustValue.falseValue.bits }
        let changed = justArraySetLength(h, target, position)
        if changed > 0 { justPublishAdoptedSheets(h, list) }
        return justAdoptedTrapResult(changed)
    }
}

nonisolated private func justAdoptedTrapResult(_ status: Int32) -> UInt64 {
    if status < 0 { return JustValue.exception.bits }
    return status == 0 ? JustValue.falseValue.bits : JustValue.trueValue.bits
}
