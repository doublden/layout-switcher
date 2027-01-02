import AppKit
import ApplicationServices
import Carbon

enum TextCoordinate: Equatable {
    case range
    case marker
    case unresolved
}

struct TextFocus {
    let pid: pid_t
    let element: AXUIElement
    let focusedElement: AXUIElement
    let caret: CFIndex
    let kind: FieldKind
    let coordinate: TextCoordinate
    var beganEmpty = false

    func sameElement(as other: TextFocus) -> Bool {
        pid == other.pid && kind == other.kind && CFEqual(element, other.element)
    }

    func sameField(as other: TextFocus) -> Bool {
        coordinate == other.coordinate && sameElement(as: other)
    }

    func at(_ offset: Int) -> TextFocus {
        TextFocus(pid: pid, element: element, focusedElement: focusedElement, caret: offset, kind: kind, coordinate: coordinate, beganEmpty: beganEmpty)
    }
}

/// Accessibility adapters operate on one focused editable element. Never
/// scan the accessibility hierarchy or read pre-existing full field values.
/// Bounded sole-content fallback requires a field proven empty at word start.
final class AXFieldAccess {
    private(set) var diagnostic: FieldDiagnostic = .uninspected

    private func attr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func param(_ element: AXUIElement, _ name: String, _ parameter: CFTypeRef) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &value) == .success else { return nil }
        return value
    }

    private func element(_ raw: CFTypeRef?, in pid: pid_t) -> AXUIElement? {
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let result = unsafeBitCast(raw, to: AXUIElement.self)
        var owner: pid_t = 0
        guard AXUIElementGetPid(result, &owner) == .success, owner == pid else { return nil }
        _ = AXUIElementSetMessagingTimeout(result, 0.045)
        return result
    }

    private func bool(_ element: AXUIElement, _ key: String) -> Bool? {
        guard let number = attr(element, key) as? NSNumber else { return nil }
        return number.boolValue
    }

    private func snapshot(_ field: AXUIElement, _ keys: [String]) -> [String: CFTypeRef] {
        var result: CFArray?
        if AXUIElementCopyMultipleAttributeValues(field, keys as CFArray, [], &result) == .success,
           let values = result as? [CFTypeRef], values.count == keys.count {
            return Dictionary(uniqueKeysWithValues: zip(keys, values))
        }
        // Unsupported attributes can fail as a group in older implementations.
        // Only the same non-content metadata may be requested individually.
        return Dictionary(uniqueKeysWithValues: keys.compactMap { key in attr(field, key).map { (key, $0) } })
    }

    func writable(_ element: AXUIElement, _ key: String) -> Bool {
        var value = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, key as CFString, &value) == .success && value.boolValue
    }

    private func focusedElement(in pid: pid_t) -> AXUIElement? {
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, 0.045)
        // Chromium enables native accessibility upon an assistive technology
        // querying the application's role. Query metadata, not page contents.
        // See chrome_browser_application_mac.mm: accessibilityRole.
        _ = attr(root, kAXRoleAttribute)
        if let field = element(attr(root, kAXFocusedUIElementAttribute), in: pid) { return field }
        let system = AXUIElementCreateSystemWide()
        _ = AXUIElementSetMessagingTimeout(system, 0.045)
        return element(attr(system, kAXFocusedUIElementAttribute), in: pid)
    }

    private func classify(_ field: AXUIElement) -> FieldKind? {
        // Never read AXValue. A secure role/subrole must be rejected before
        // querying editability or metadata.
        let meta = snapshot(field, [kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent", "AXSecure", "AXIsEditable", "AXEditable", kAXEnabledAttribute, "AXReadOnly"])
        let role = meta[kAXRoleAttribute] as? String ?? ""
        let subrole = meta[kAXSubroleAttribute] as? String
        func flag(_ name: String) -> Bool? { (meta[name] as? NSNumber)?.boolValue }
        let identity = (role + " " + (subrole ?? "")).lowercased()
        guard !identity.contains("secure"), !identity.contains("password"),
              flag("AXProtectedContent") != true, flag("AXSecure") != true else {
            diagnostic = .protected
            return nil
        }
        let generic = ["AXGroup", "AXWebArea"].contains(role)
        guard ["AXTextArea", "AXTextField", "AXSearchField"].contains(role) || generic else {
            diagnostic = .unsupportedRole
            return nil
        }
        let editable = flag("AXIsEditable") ?? flag("AXEditable")
        var hints: [String] = []
        if role == "AXTextField" || role == "AXSearchField" {
            // Labels/identifiers are metadata only, discarded immediately.
            let labels = snapshot(field, [kAXIdentifierAttribute, kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue"])
            hints = labels.values.compactMap { $0 as? String }.filter { $0.utf16.count <= 128 }
        }
        var explicitlyOwned = false
        var boundedMarkers = false
        if generic, editable == true {
            var pid: pid_t = 0
            if AXUIElementGetPid(field, &pid) == .success {
                explicitlyOwned = ["AXEditableAncestor", "AXHighestEditableAncestor"].contains { name in
                    guard let owner = element(attr(field, name), in: pid) else { return false }
                    return CFEqual(owner, field)
                }
            }
            if explicitlyOwned, let selected = markerRange(attr(field, "AXSelectedTextMarkerRange")),
               let bounds = markerBounds(field), let positions = indexes(field, selected) {
                boundedMarkers = FieldPolicy.selectionWithinField(start: positions.0, end: positions.1, fieldStart: bounds.0, fieldEnd: bounds.1) != nil
            }
        }
        let evidence = FieldEvidence(role: role, subrole: subrole, editable: editable,
            enabled: flag(kAXEnabledAttribute), readOnly: flag("AXReadOnly"),
            valueWritable: editable == true ? false : writable(field, kAXValueAttribute),
            selectionTextWritable: editable == true ? false : writable(field, kAXSelectedTextAttribute), hints: hints,
            explicitEditableOwner: explicitlyOwned, boundedMarkerSelection: boundedMarkers)
        let result = FieldPolicy.classify(evidence)
        diagnostic = result.1
        return result.0
    }

    private func resolve(in pid: pid_t) -> (AXUIElement, AXUIElement, FieldKind)? {
        guard !IsSecureEventInputEnabled() else { diagnostic = .protected; return nil }
        guard let raw = focusedElement(in: pid) else { diagnostic = .noFocus; return nil }
        if let kind = classify(raw) { return (raw, raw, kind) }
        // A WebKit rich-text child may have a nontext role but expose its
        // immediate editable ancestor. Never escape an explicitly denied field.
        guard diagnostic == .unsupportedRole,
              let parent = element(attr(raw, "AXEditableAncestor"), in: pid),
              !CFEqual(parent, raw), let kind = classify(parent) else { return nil }
        return (parent, raw, kind)
    }

    private func parseRange(_ raw: CFTypeRef?) -> NSRange? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = unsafeBitCast(raw, to: AXValue.self)
        var range = CFRange()
        guard AXValueGetValue(value, .cfRange, &range),
              FieldPolicy.validRange(location: range.location, length: range.length) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private func markerRange(_ raw: CFTypeRef?) -> AXTextMarkerRange? {
        guard let raw, CFGetTypeID(raw) == AXTextMarkerRangeGetTypeID() else { return nil }
        return unsafeBitCast(raw, to: AXTextMarkerRange.self)
    }

    private func marker(_ raw: CFTypeRef?) -> AXTextMarker? {
        guard let raw, CFGetTypeID(raw) == AXTextMarkerGetTypeID() else { return nil }
        return unsafeBitCast(raw, to: AXTextMarker.self)
    }

    private func index(_ element: AXUIElement, _ marker: AXTextMarker) -> Int? {
        guard let value = param(element, "AXIndexForTextMarker", marker) as? NSNumber,
              value.intValue >= 0 else { return nil }
        return value.intValue
    }

    private func indexes(_ field: AXUIElement, _ range: AXTextMarkerRange) -> (Int, Int)? {
        let first = AXTextMarkerRangeCopyStartMarker(range)
        let last = AXTextMarkerRangeCopyEndMarker(range)
        guard let start = index(field, first), let end = index(field, last), start <= end else { return nil }
        return (start, end)
    }

    private func markerBounds(_ field: AXUIElement) -> (Int, Int)? {
        guard let range = markerRange(param(field, "AXTextMarkerRangeForUIElement", field)),
              let bounds = indexes(field, range) else { return nil }
        return bounds
    }

    func trackingSelection(in pid: pid_t) -> (focus: TextFocus, length: Int)? {
        guard let (field, raw, kind) = resolve(in: pid) else { return nil }
        if let actual = selection(field: field, raw: raw, kind: kind, pid: pid) { return actual }
        // Only a known editable nonsecure focus may collect a tentative word.
        // No edit is possible until a fresh real caret and exact range exist.
        guard diagnostic == .missingSelection else { return nil }
        return (TextFocus(pid: pid, element: field, focusedElement: raw, caret: -1, kind: kind, coordinate: .unresolved), 0)
    }

    func selection(in pid: pid_t) -> (focus: TextFocus, length: Int)? {
        guard let (field, raw, kind) = resolve(in: pid) else { return nil }
        return selection(field: field, raw: raw, kind: kind, pid: pid)
    }

    private func selection(field: AXUIElement, raw: AXUIElement, kind: FieldKind, pid: pid_t) -> (focus: TextFocus, length: Int)? {
        // Multiple/cross-field selections are not a single insertion point.
        let selection = snapshot(field, [kAXSelectedTextRangesAttribute, kAXSelectedTextRangeAttribute, "AXSelectedTextMarkerRange", kAXNumberOfCharactersAttribute])
        let characterCount = (selection[kAXNumberOfCharactersAttribute] as? NSNumber)?.intValue
        let ranges = selection[kAXSelectedTextRangesAttribute] as? [CFTypeRef]
        if let ranges, ranges.count > 1 { diagnostic = .multipleSelections; return nil }
        let normal = parseRange(selection[kAXSelectedTextRangeAttribute]) ??
            ranges.flatMap({ $0.count == 1 ? parseRange($0[0]) : nil })
        // Atomic text controls expose field-relative CFRange directly. Prefer
        // it over Chromium's document-relative marker indexes; using a marker
        // from one field and recreating it from a page index can return text
        // from elsewhere even when its length and caret appear correct.
        let role = attr(field, kAXRoleAttribute) as? String ?? ""
        if let normal, FieldPolicy.prefersDirectRange(role: role) {
            diagnostic = .ready
            return (TextFocus(pid: pid, element: field, focusedElement: raw, caret: normal.location, kind: kind, coordinate: .range, beganEmpty: characterCount == 0 && normal.location == 0 && normal.length == 0), normal.length)
        }
        // Generic rich editing owners require the field-bounded marker API.
        if let selected = markerRange(selection["AXSelectedTextMarkerRange"]),
           let bounds = markerBounds(field), let positions = indexes(field, selected),
           let relative = FieldPolicy.selectionWithinField(start: positions.0, end: positions.1, fieldStart: bounds.0, fieldEnd: bounds.1) {
            diagnostic = .ready
            return (TextFocus(pid: pid, element: field, focusedElement: raw, caret: relative.location, kind: kind, coordinate: .marker, beganEmpty: characterCount == 0 && relative.location == 0 && relative.length == 0), relative.length)
        }
        diagnostic = .missingSelection
        return nil
    }

    func stillFocused(_ focus: TextFocus) -> Bool {
        guard !IsSecureEventInputEnabled(), let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier == focus.pid, let raw = focusedElement(in: focus.pid) else { return false }
        // Re-resolve a rich-text child but never assume a new focus is the same field.
        if CFEqual(raw, focus.focusedElement) || CFEqual(raw, focus.element) {
            let meta = snapshot(focus.element, [kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent", "AXSecure", kAXEnabledAttribute, "AXReadOnly", "AXIsEditable", "AXEditable"])
            let identity = ((meta[kAXRoleAttribute] as? String ?? "") + " " + (meta[kAXSubroleAttribute] as? String ?? "")).lowercased()
            // Fail closed if the element disappeared, became protected or no
            // longer exposes a supported text role.
            let role = meta[kAXRoleAttribute] as? String ?? ""
            if ["AXGroup", "AXWebArea"].contains(role) { return classify(focus.element) == focus.kind }
            return ["AXTextArea", "AXTextField", "AXSearchField"].contains(role) &&
                !identity.contains("secure") && !identity.contains("password") &&
                (meta["AXProtectedContent"] as? NSNumber)?.boolValue != true &&
                (meta["AXSecure"] as? NSNumber)?.boolValue != true &&
                (meta[kAXEnabledAttribute] as? NSNumber)?.boolValue != false &&
                (meta["AXReadOnly"] as? NSNumber)?.boolValue != true &&
                (meta["AXIsEditable"] as? NSNumber)?.boolValue != false &&
                (meta["AXEditable"] as? NSNumber)?.boolValue != false
        }
        let childRole = ((attr(raw, kAXRoleAttribute) as? String ?? "") + " " + (attr(raw, kAXSubroleAttribute) as? String ?? "")).lowercased()
        guard !childRole.contains("secure"), !childRole.contains("password"), bool(raw, "AXProtectedContent") != true else { return false }
        guard let owner = element(attr(raw, "AXEditableAncestor"), in: focus.pid) else { return false }
        return CFEqual(owner, focus.element) && classify(owner) == focus.kind
    }

    private func rangeValue(_ location: Int, _ length: Int) -> AXValue? {
        guard FieldPolicy.validRange(location: location, length: length) else { return nil }
        var range = CFRange(location: location, length: length)
        return AXValueCreate(.cfRange, &range)
    }

    private func markerValue(_ focus: TextFocus, length: Int) -> AXTextMarkerRange? {
        guard let bounds = markerBounds(focus.element),
              FieldPolicy.validRange(location: focus.caret, length: length, upperBound: bounds.1 - bounds.0) else { return nil }
        let start = bounds.0 + focus.caret
        let end = start + length
        guard let a = marker(param(focus.element, "AXTextMarkerForIndex", NSNumber(value: start))),
              let b = marker(param(focus.element, "AXTextMarkerForIndex", NSNumber(value: end))) else { return nil }
        return AXTextMarkerRangeCreate(nil, a, b)
    }

    func read(_ focus: TextFocus, length: Int, expected: ((String) -> Bool)? = nil) -> String? {
        guard !IsSecureEventInputEnabled(), length <= 4096, FieldPolicy.validRange(location: focus.caret, length: length) else { return nil }
        if length == 0 { return "" }
        var result: String?
        switch focus.coordinate {
        case .range:
            guard let range = rangeValue(focus.caret, length) else { return nil }
            result = (param(focus.element, kAXStringForRangeParameterizedAttribute, range) as? String) ??
                (param(focus.element, kAXAttributedStringForRangeParameterizedAttribute, range) as? NSAttributedString)?.string
            if result == nil, let markers = markerValue(focus, length: length) {
                result = (param(focus.element, "AXStringForTextMarkerRange", markers) as? String) ??
                    (param(focus.element, "AXAttributedStringForTextMarkerRange", markers) as? NSAttributedString)?.string
            }
        case .marker:
            if let range = markerValue(focus, length: length) {
                result = (param(focus.element, "AXStringForTextMarkerRange", range) as? String) ??
                    (param(focus.element, "AXAttributedStringForTextMarkerRange", range) as? NSAttributedString)?.string
            }
        case .unresolved:
            return nil
        }
        // Some providers return an empty or incorrect range instead of an
        // AX error. If the entire field is provably only our fresh short word,
        // independently verify its bounded AXValue, not a pre-existing value.
        if FieldPolicy.rangeReadNeedsFallback(result, length: length, expected: expected), FieldPolicy.soleTypedContentMayBeRead(beganEmpty: focus.beganEmpty,
                start: focus.caret, length: length,
                currentCount: (attr(focus.element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue),
           let now = selection(in: focus.pid), now.focus.sameField(as: focus),
           now.length == 0, now.focus.caret == length, stillFocused(focus) {
            // The field was proven empty before typing and its current
            // reported size equals only the just-typed bounded fragment.
            // Some native/Qt providers offer no range-read API. Never read a
            // pre-existing field value, a longer document or an unrelated prefix.
            result = attr(focus.element, kAXValueAttribute) as? String
        }
        guard let result, result.utf16.count == length else { diagnostic = .rangeUnavailable; return nil }
        return result
    }

    func canSelect(_ focus: TextFocus) -> Bool {
        focus.coordinate != .unresolved && writable(focus.element, focus.coordinate == .range ? kAXSelectedTextRangeAttribute : "AXSelectedTextMarkerRange")
    }

    func setSelection(_ focus: TextFocus, length: Int) -> Bool {
        guard stillFocused(focus), canSelect(focus) else { return false }
        switch focus.coordinate {
        case .range:
            guard let range = rangeValue(focus.caret, length) else { return false }
            return AXUIElementSetAttributeValue(focus.element, kAXSelectedTextRangeAttribute as CFString, range) == .success
        case .marker:
            guard let range = markerValue(focus, length: length) else { return false }
            return AXUIElementSetAttributeValue(focus.element, "AXSelectedTextMarkerRange" as CFString, range) == .success
        case .unresolved: return false
        }
    }

    func replaceSelection(_ focus: TextFocus, text: String) -> Bool {
        guard stillFocused(focus), writable(focus.element, kAXSelectedTextAttribute) else { return false }
        return AXUIElementSetAttributeValue(focus.element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }
}
