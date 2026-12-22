// HTML constraint validation over the current state of the host controls.

import Foundation

nonisolated struct JustFormValidity: OptionSet, Sendable {
    let rawValue: UInt16
    static let valueMissing = Self(rawValue: 1 << 0)
    static let typeMismatch = Self(rawValue: 1 << 1)
    static let patternMismatch = Self(rawValue: 1 << 2)
    static let tooLong = Self(rawValue: 1 << 3)
    static let tooShort = Self(rawValue: 1 << 4)
    static let rangeUnderflow = Self(rawValue: 1 << 5)
    static let rangeOverflow = Self(rawValue: 1 << 6)
    static let stepMismatch = Self(rawValue: 1 << 7)
    static let badInput = Self(rawValue: 1 << 8)
    static let customError = Self(rawValue: 1 << 9)
}

nonisolated private let justFormPatternTypes: Set<String> = ["text", "search", "tel", "url", "email", "password"]
nonisolated private let justFormReadOnlyTypes: Set<String> = justFormPatternTypes.union(["date", "month", "week", "time", "datetime-local", "number"])
nonisolated let justFormNumericTypes: Set<String> = ["date", "month", "week", "time", "datetime-local", "number", "range"]
nonisolated private let justFormEmail = try! NSRegularExpression(
    pattern: #"^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$"#
)
nonisolated private let justFormURL = try! NSRegularExpression(pattern: #"^[a-zA-Z][a-zA-Z0-9+.-]*:[^\s]*$"#)

nonisolated func justFormWillValidate(_ node: JustHostNode) -> Bool {
    switch justFormTag(node) {
    case "input":
        let type = justFormInputType(node)
        if type == "hidden" || type == "reset" || type == "button" { return false }
        if justFormReadOnlyTypes.contains(type), justFormHas(node, "readonly") { return false }
    case "button":
        if !justFormIsSubmitButton(node) { return false }
    case "textarea":
        if justFormHas(node, "readonly") { return false }
    case "select":
        break
    default:
        return false
    }
    return !justFormIsDisabled(node) && !justFormHasAncestor(node, "datalist")
}

nonisolated private func justFormRegexMatches(_ regexp: NSRegularExpression, _ value: String) -> Bool {
    let full = NSRange(location: 0, length: value.utf16.count)
    return regexp.firstMatch(in: value, range: full)?.range == full
}

/// HTML patterns use the ECMAScript v flag. Circuit-breaking an unusable pattern has the same effect as no pattern.
nonisolated private func justFormPatternMismatch(_ pattern: String, _ values: [String]) -> Bool {
    let result = Array("^(?:\(pattern))$".utf16).withUnsafeBufferPointer {
        regExpCompile(units16: $0, flags: [.unicodeSets, .sticky])
    }
    guard result.error == nil else { return false }
    var scratch = RegExpScratch()
    defer { scratch.free() }
    return result.bytecode.withUnsafeBufferPointer { code in
        withUnsafeTemporaryAllocation(of: Int32.self, capacity: max(1, regExpCaptureCount(code)) * 2) { captures in
            for value in values {
                var input = Array(value.utf16)
                input.append(0)
                let length = input.count - 1
                let status = input.withUnsafeBufferPointer { units in
                    regExpExec(code: code, input: UnsafeRawPointer(units.baseAddress!), isLatin1: false, length: length,
                               start: 0, scratch: &scratch, captures: captures.baseAddress!)
                }
                if status == .noMatch || (status == .match && Int(captures[1]) != length) { return true }
            }
            return false
        }
    }
}

nonisolated private func justFormLengthValidity(_ node: JustHostNode, _ entry: JustFormControlState?, value: String) -> JustFormValidity {
    guard entry?.userEdited == true else { return [] }
    let length = value.utf16.count
    var result: JustFormValidity = []
    if let maximum = justFormParseNonNeg(justFormAttr(node, "maxlength")), length > maximum { result.insert(.tooLong) }
    if let minimum = justFormParseNonNeg(justFormAttr(node, "minlength")), length > 0, length < minimum { result.insert(.tooShort) }
    return result
}

nonisolated func justFormValidity(_ h: JustHeapPtr, _ node: JustHostNode) -> JustFormValidity {
    guard justFormWillValidate(node) else { return [] }
    let state = justDOMPage(h).forms
    let entry = state?.entry(node)
    let required = justFormHas(node, "required")
    var result: JustFormValidity = []
    if entry?.customValidity.isEmpty == false { result.insert(.customError) }
    switch justFormTag(node) {
    case "input":
        let type = justFormInputType(node)
        let value = justFormInputValue(state, node)
        switch type {
        case "checkbox":
            if required && !justFormCheckedness(state, node) { result.insert(.valueMissing) }
        case "radio":
            let group = [node] + justFormRadioGroup(node)
            if group.contains(where: { justFormHas($0, "required") }) && !group.contains(where: { justFormCheckedness(state, $0) }) {
                result.insert(.valueMissing)
            }
        case "file":
            if required { result.insert(.valueMissing) }
        default:
            guard justFormValueMode(type) == .value else { return result }
            if entry?.badInput == true { result.insert(.badInput) }
            if value.isEmpty {
                if required { result.insert(.valueMissing) }
                return result
            }
            let values = type == "email" && justFormHas(node, "multiple")
                ? value.split(separator: ",", omittingEmptySubsequences: false).map(String.init) : [value]
            if type == "email", values.contains(where: { !justFormRegexMatches(justFormEmail, $0) }) { result.insert(.typeMismatch) }
            if type == "url", !justFormRegexMatches(justFormURL, value) { result.insert(.typeMismatch) }
            if justFormPatternTypes.contains(type) {
                if let pattern = justFormAttr(node, "pattern"), justFormPatternMismatch(pattern, values) { result.insert(.patternMismatch) }
                result.formUnion(justFormLengthValidity(node, entry, value: value))
            }
            if let number = justFormNumericValue(type, value) {
                let steps = JustFormSteps(node, type)
                if let minimum = steps.minimum, number < minimum { result.insert(.rangeUnderflow) }
                if let maximum = steps.maximum, number > maximum { result.insert(.rangeOverflow) }
                if steps.mismatches(number) { result.insert(.stepMismatch) }
            }
        }
    case "textarea":
        let value = justFormAPIValue(justFormTextareaRaw(state, node))
        if required && value.isEmpty { result.insert(.valueMissing) }
        result.formUnion(justFormLengthValidity(node, entry, value: value))
    case "select":
        if required {
            let selected = justFormSelectedOptions(state, node)
            if selected.isEmpty { result.insert(.valueMissing) }
            else if !justFormHas(node, "multiple"), justFormDisplaySize(node) <= 1,
                    let first = justFormOptions(node).first, first.justParent === node,
                    selected.first === first, justFormOptionValue(first).isEmpty { result.insert(.valueMissing) }
        }
    default:
        break
    }
    return result
}

nonisolated private func justFormValidationMessage(_ h: JustHeapPtr, _ node: JustHostNode) -> String {
    let validity = justFormValidity(h, node)
    let type = justFormInputType(node)
    if validity.contains(.customError) { return justDOMPage(h).forms?.entry(node)?.customValidity ?? "" }
    if validity.contains(.valueMissing) {
        if justFormTag(node) == "select" { return "Select an item in the list." }
        if type == "checkbox" { return "Select this checkbox." }
        return "Fill out this field"
    }
    if validity.contains(.typeMismatch) { return type == "email" ? "Enter an email address" : "Enter a URL" }
    if validity.contains(.patternMismatch) { return "Match the requested format" }
    if validity.contains(.tooLong) { return "Use no more than " + (justFormAttr(node, "maxlength") ?? "") + " characters" }
    if validity.contains(.tooShort) { return "Use at least " + (justFormAttr(node, "minlength") ?? "") + " characters" }
    if validity.contains(.rangeUnderflow) { return "Value must be greater than or equal to " + (justFormAttr(node, "min") ?? "") }
    if validity.contains(.rangeOverflow) { return "Value must be less than or equal to " + (justFormAttr(node, "max") ?? "") }
    if !validity.isEmpty { return "Enter a valid value" }
    return ""
}

nonisolated func justFormCheckValidity(_ h: JustHeapPtr, _ target: JustHostNode, report: Bool) -> Bool {
    let candidates = justFormTag(target) == "form" ? justFormControls(target) : [target]
    let invalid = candidates.filter { !justFormValidity(h, $0).isEmpty }
    var focus: JustHostNode?
    for control in invalid {
        let uncanceled = justDOMFireAt(h, control, JustHostEvent(.event, "invalid", cancelable: true))
        if report && uncanceled && focus == nil && justDOMIsConnected(control) { focus = control }
        if justLoopTerminated(h) { return false }
    }
    if let focus { justDOMFocus(h, focus) }
    return invalid.isEmpty
}

nonisolated private final class JustValidityStateImpl: JustWrapperImpl {
    let node: JustHostNode
    init(node: JustHostNode) { self.node = node }
}

nonisolated private func justValidityOf(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustFormValidity {
    justFormValidity(h, justImplOf(object, JustValidityStateImpl.self).node)
}

nonisolated private func justNewValidityState(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justImplNewWrapper(h, "ValidityState", JustValidityStateImpl(node: justDOMN(object)))
}

nonisolated private func justFormSetCustomValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ error: JustValue) {
    justFormsState(h).make(justDOMN(object)).customValidity = justDOMStr(h, error)
}

// MARK: - Numeric controls

nonisolated private let justFormDay = 86_400_000.0
nonisolated private let justFormWeek = 604_800_000.0

nonisolated private let justFormCalendar: Calendar = {
    var calendar = Calendar(identifier: .iso8601)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}()

nonisolated private func justFormTimeNumber(_ value: Substring) -> Double? {
    let parts = value.split(separator: ":")
    guard parts.count >= 2, let hour = Int(parts[0]), hour < 24,
          let minute = Int(parts[1]), minute < 60 else { return nil }
    let second = parts.count == 3 ? Double(parts[2]) ?? 60 : 0
    guard second < 60 else { return nil }
    return (Double(hour * 3_600 + minute * 60) + second) * 1_000
}

nonisolated func justFormNumericValue(_ type: String, _ value: String) -> Double? {
    if type == "number" || type == "range" {
        let value = justFormParseFloat(value)
        return value.isFinite ? value : nil
    }
    guard justFormMatchesDate(type, value) else { return nil }
    if type == "time" { return justFormTimeNumber(value[...]) }
    let sections = value.split(whereSeparator: { $0 == "T" || $0 == " " })
    let pieces = sections[0].split(separator: "-")
    guard let year = Int(pieces[0]), (1...275_760).contains(year) else { return nil }
    if type == "week" {
        guard let week = Int(pieces[1].dropFirst()), (1...53).contains(week),
              let date = justFormCalendar.date(from: DateComponents(weekday: 2, weekOfYear: week, yearForWeekOfYear: year)),
              justFormCalendar.component(.weekOfYear, from: date) == week else { return nil }
        return date.timeIntervalSince1970 * 1_000
    }
    guard let month = Int(pieces[1]), (1...12).contains(month) else { return nil }
    if type == "month" { return Double((year - 1970) * 12 + month - 1) }
    guard let day = Int(pieces[2]), (1...31).contains(day),
          let date = justFormCalendar.date(from: DateComponents(year: year, month: month, day: day)),
          justFormCalendar.component(.day, from: date) == day else { return nil }
    let start = date.timeIntervalSince1970 * 1_000
    if type == "date" { return start }
    guard let time = justFormTimeNumber(sections[1]) else { return nil }
    return start + time
}

nonisolated private func justFormTimeText(_ value: Int64) -> String {
    let remainder = value % 60_000
    let minute = String(format: "%02lld:%02lld", value / 3_600_000, value / 60_000 % 60)
    guard remainder != 0 else { return minute }
    let seconds = minute + String(format: ":%02lld", remainder / 1_000)
    let millis = remainder % 1_000
    if millis == 0 { return seconds }
    var fraction = String(format: "%03lld", millis)
    while fraction.last == "0" { fraction.removeLast() }
    return seconds + "." + fraction
}

nonisolated private func justFormNumericText(_ type: String, _ value: Double) -> String? {
    guard value.isFinite else { return nil }
    if type == "number" || type == "range" { return justFormNumberText(value) }
    if type == "month" {
        guard abs(value) < 3_500_000, let month = Int(exactly: value.rounded(.down)) else { return nil }
        let year = 1970 + Int(floor(Double(month) / 12))
        guard year >= 1 else { return nil }
        let oneBasedMonth = (month % 12 + 12) % 12 + 1
        return String(format: "%04d-%02d", year, oneBasedMonth)
    }
    if type == "time" {
        guard value >= 0, value < justFormDay else { return nil }
        return justFormTimeText(Int64(value))
    }
    guard abs(value) <= 8.64e15 else { return nil }
    let date = Date(timeIntervalSince1970: value / 1_000)
    let parts = justFormCalendar.dateComponents([.era, .year, .month, .day, .yearForWeekOfYear, .weekOfYear], from: date)
    guard parts.era == 1, let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
    if type == "week", let weekYear = parts.yearForWeekOfYear, let week = parts.weekOfYear {
        return String(format: "%04d-W%02d", weekYear, week)
    }
    let dateText = String(format: "%04d-%02d-%02d", year, month, day)
    if type == "date" { return dateText }
    let time = Int64(value - floor(value / justFormDay) * justFormDay)
    return dateText + "T" + justFormTimeText(time)
}

nonisolated private struct JustFormSteps {
    let minimum: Double?
    let maximum: Double?
    let step: Double?
    let origin: Double

    init(_ node: JustHostNode, _ type: String) {
        minimum = justFormAttr(node, "min").flatMap { justFormNumericValue(type, $0) } ?? (type == "range" ? 0 : nil)
        let upper = justFormAttr(node, "max").flatMap { justFormNumericValue(type, $0) }
        maximum = type == "range" ? max(upper ?? 100, minimum ?? 0) : upper
        origin = minimum ?? justFormAttr(node, "value").flatMap { justFormNumericValue(type, $0) } ?? (type == "week" ? -259_200_000 : 0)
        let raw = justFormAttr(node, "step").map(justFormLower)
        if raw == "any" { step = nil; return }
        let parsed = raw.map(justFormParseFloat) ?? .nan
        let time = type == "time" || type == "datetime-local"
        let scale = type == "date" ? justFormDay : type == "week" ? justFormWeek : time ? 1_000 : 1
        let number = parsed > 0 && parsed.isFinite ? parsed : time ? 60 : 1
        step = number * scale
    }

    func mismatches(_ value: Double) -> Bool {
        guard let step, step.isFinite else { return false }
        let units = (value - origin) / step
        return abs(units - units.rounded()) > 1e-7
    }
}

nonisolated func justFormRangeAlign(_ node: JustHostNode, _ value: Double) -> Double {
    let steps = JustFormSteps(node, "range")
    guard let step = steps.step, step.isFinite,
          let minimum = steps.minimum, let maximum = steps.maximum else { return value }
    let units = (value - steps.origin) / step
    let upper = floor((maximum - steps.origin) / step + 1e-7)
    let lower = ceil((minimum - steps.origin) / step - 1e-7)
    return steps.origin + min(max(floor(units + 0.5), lower), upper) * step
}

nonisolated func justImpl_HTMLInputElement_get_valueAsNumber(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Double {
    let node = justDOMN(object)
    return justFormNumericValue(justFormInputType(node), justFormControlValue(h, node)) ?? .nan
}

nonisolated func justImpl_HTMLInputElement_set_valueAsNumber(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ value: Double) {
    let node = justDOMN(object)
    let type = justFormInputType(node)
    guard justFormNumericTypes.contains(type) else { justThrowDOMException(h, "InvalidStateError", "This input element does not support Number values."); return }
    if value.isInfinite { _ = justThrow(h, .typeError, "The provided value is non-finite."); return }
    justSetFormControlValue(h, node, justFormNumericText(type, value) ?? "")
}

nonisolated private func justFormStep(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ count: Int64) {
    let node = justDOMN(object)
    let type = justFormInputType(node)
    let steps = JustFormSteps(node, type)
    guard justFormNumericTypes.contains(type), let step = steps.step else {
        justThrowDOMException(h, "InvalidStateError", "This input element does not support stepping.")
        return
    }
    guard count != 0,
          steps.maximum.map({ $0 >= (steps.minimum ?? -.infinity) }) ?? true else { return }
    let current = justFormNumericValue(type, justFormControlValue(h, node)) ?? 0
    let units = (current - steps.origin) / step
    var next = units.rounded()
    if steps.mismatches(current) {
        next = count > 0 ? ceil(units) + Double(count - 1) : floor(units) + Double(count + 1)
    } else {
        next += Double(count)
    }
    if let min = steps.minimum { next = max(next, ceil((min - steps.origin) / step - 1e-7)) }
    if let max = steps.maximum { next = Swift.min(next, floor((max - steps.origin) / step + 1e-7)) }
    let result = steps.origin + step * next
    guard count > 0 ? result >= current : result <= current,
          let text = justFormNumericText(type, result) else { return }
    justSetFormControlValue(h, node, text)
}

nonisolated func justImpl_HTMLInputElement_stepUp(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ count: Int32) {
    justFormStep(h, object, Int64(count))
}
nonisolated func justImpl_HTMLInputElement_stepDown(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ count: Int32) {
    justFormStep(h, object, -Int64(count))
}

// MARK: - WebIDL bindings

nonisolated func justImpl_ValidityState_get_valueMissing(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justValidityOf(h, object).contains(.valueMissing)
}
nonisolated func justImpl_ValidityState_get_typeMismatch(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justValidityOf(h, object).contains(.typeMismatch)
}
nonisolated func justImpl_ValidityState_get_patternMismatch(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justValidityOf(h, object).contains(.patternMismatch)
}
nonisolated func justImpl_ValidityState_get_tooLong(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justValidityOf(h, object).contains(.tooLong)
}
nonisolated func justImpl_ValidityState_get_tooShort(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justValidityOf(h, object).contains(.tooShort)
}
nonisolated func justImpl_ValidityState_get_rangeUnderflow(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justValidityOf(h, object).contains(.rangeUnderflow)
}
nonisolated func justImpl_ValidityState_get_rangeOverflow(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justValidityOf(h, object).contains(.rangeOverflow)
}
nonisolated func justImpl_ValidityState_get_stepMismatch(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justValidityOf(h, object).contains(.stepMismatch)
}
nonisolated func justImpl_ValidityState_get_badInput(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justValidityOf(h, object).contains(.badInput)
}
nonisolated func justImpl_ValidityState_get_customError(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justValidityOf(h, object).contains(.customError)
}
nonisolated func justImpl_ValidityState_get_valid(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justValidityOf(h, object).isEmpty
}

nonisolated func justImpl_HTMLInputElement_get_willValidate(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormWillValidate(justDOMN(object))
}
nonisolated func justImpl_HTMLInputElement_get_validity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justNewValidityState(h, object)
}
nonisolated func justImpl_HTMLInputElement_get_validationMessage(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justFormValidationMessage(h, justDOMN(object)))
}
nonisolated func justImpl_HTMLInputElement_setCustomValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ error: JustValue) {
    justFormSetCustomValidity(h, object, error)
}
nonisolated func justImpl_HTMLInputElement_checkValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormCheckValidity(h, justDOMN(object), report: false)
}
nonisolated func justImpl_HTMLInputElement_reportValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormCheckValidity(h, justDOMN(object), report: true)
}

nonisolated func justImpl_HTMLTextAreaElement_get_willValidate(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormWillValidate(justDOMN(object))
}
nonisolated func justImpl_HTMLTextAreaElement_get_validity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justNewValidityState(h, object)
}
nonisolated func justImpl_HTMLTextAreaElement_get_validationMessage(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justFormValidationMessage(h, justDOMN(object)))
}
nonisolated func justImpl_HTMLTextAreaElement_setCustomValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ error: JustValue) {
    justFormSetCustomValidity(h, object, error)
}
nonisolated func justImpl_HTMLTextAreaElement_checkValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormCheckValidity(h, justDOMN(object), report: false)
}
nonisolated func justImpl_HTMLTextAreaElement_reportValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormCheckValidity(h, justDOMN(object), report: true)
}

nonisolated func justImpl_HTMLSelectElement_get_willValidate(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormWillValidate(justDOMN(object))
}
nonisolated func justImpl_HTMLSelectElement_get_validity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justNewValidityState(h, object)
}
nonisolated func justImpl_HTMLSelectElement_get_validationMessage(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justFormValidationMessage(h, justDOMN(object)))
}
nonisolated func justImpl_HTMLSelectElement_setCustomValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ error: JustValue) {
    justFormSetCustomValidity(h, object, error)
}
nonisolated func justImpl_HTMLSelectElement_checkValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormCheckValidity(h, justDOMN(object), report: false)
}
nonisolated func justImpl_HTMLSelectElement_reportValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormCheckValidity(h, justDOMN(object), report: true)
}

nonisolated func justImpl_HTMLButtonElement_get_willValidate(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormWillValidate(justDOMN(object))
}
nonisolated func justImpl_HTMLButtonElement_get_validity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justNewValidityState(h, object)
}
nonisolated func justImpl_HTMLButtonElement_get_validationMessage(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justFormValidationMessage(h, justDOMN(object)))
}
nonisolated func justImpl_HTMLButtonElement_setCustomValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ error: JustValue) {
    justFormSetCustomValidity(h, object, error)
}
nonisolated func justImpl_HTMLButtonElement_checkValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormCheckValidity(h, justDOMN(object), report: false)
}
nonisolated func justImpl_HTMLButtonElement_reportValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormCheckValidity(h, justDOMN(object), report: true)
}

nonisolated func justImpl_HTMLFieldSetElement_get_willValidate(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormWillValidate(justDOMN(object))
}
nonisolated func justImpl_HTMLFieldSetElement_get_validity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justNewValidityState(h, object)
}
nonisolated func justImpl_HTMLFieldSetElement_get_validationMessage(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> JustValue {
    justDOMNewStr(h, justFormValidationMessage(h, justDOMN(object)))
}
nonisolated func justImpl_HTMLFieldSetElement_setCustomValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject, _ error: JustValue) {
    justFormSetCustomValidity(h, object, error)
}
nonisolated func justImpl_HTMLFieldSetElement_checkValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormCheckValidity(h, justDOMN(object), report: false)
}
nonisolated func justImpl_HTMLFieldSetElement_reportValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormCheckValidity(h, justDOMN(object), report: true)
}

nonisolated func justImpl_HTMLFormElement_checkValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormCheckValidity(h, justDOMN(object), report: false)
}
nonisolated func justImpl_HTMLFormElement_reportValidity(_ h: JustHeapPtr, _ object: JustHTMLElementObject) -> Bool {
    justFormCheckValidity(h, justDOMN(object), report: true)
}
