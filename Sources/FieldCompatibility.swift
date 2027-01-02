import Foundation

/// Only capabilities and bounded offsets are retained. No field value, labels,
/// URL, application name or typed text is exported in diagnostics.
enum FieldDiagnostic: String, CaseIterable, Equatable {
    case uninspected, ready, protected, unsupportedRole, notEditable
    case noFocus, missingSelection, multipleSelections, rangeUnavailable
    case caretMismatch, lowConfidence, editUnconfirmed, switched, sourceUnavailable
}

enum FieldKind: Equatable {
    case multiline, singleLine, search, address
}

struct FieldEvidence {
    var role: String
    var subrole: String? = nil
    var editable: Bool? = nil
    var enabled: Bool? = nil
    var readOnly: Bool? = nil
    var protectedContent: Bool = false
    var valueWritable: Bool = false
    var selectionTextWritable: Bool = false
    var hints: [String] = []
    var explicitEditableOwner = false
    var boundedMarkerSelection = false
}

enum FieldPolicy {
    static func classify(_ evidence: FieldEvidence) -> (FieldKind?, FieldDiagnostic) {
        let role = evidence.role
        let subrole = evidence.subrole ?? ""
        let identity = (role + " " + subrole).lowercased()
        // Explicit denials take precedence over all writable attributes.
        if evidence.protectedContent || identity.contains("secure") || identity.contains("password") {
            return (nil, .protected)
        }
        let generic = ["AXGroup", "AXWebArea"].contains(role)
        guard ["AXTextArea", "AXTextField", "AXSearchField"].contains(role) || generic else {
            return (nil, .unsupportedRole)
        }
        // Real web-based editors may expose an editable container, not a text
        // role. A whole web page or arbitrary group is not an editable owner.
        if generic && !(evidence.editable == true && evidence.explicitEditableOwner && evidence.boundedMarkerSelection) {
            return (nil, .unsupportedRole)
        }
        guard evidence.enabled != false, evidence.editable != false, evidence.readOnly != true,
              evidence.editable == true || evidence.valueWritable || evidence.selectionTextWritable else {
            return (nil, .notEditable)
        }
        // Inspect only field metadata, never field contents. Deny recognizable
        // authentication and payment fields, including ordinary text inputs.
        let metadata = evidence.hints.joined(separator: " ").lowercased()
        let blocked = ["password", "passcode", "one-time", "one time code", "otp", "pin code",
                       "username", "user name", "login", "sign in", "email address", "e-mail address",
                       "credit card", "card number", "security code", "cvv", "пароль", "логин",
                       "код подтверждения", "номер карты", "адрес электронной почты"]
        if blocked.contains(where: { metadata.contains($0) }) { return (nil, .protected) }
        if role == "AXTextArea" || generic { return (.multiline, .ready) }
        if ["address bar", "address or search", "search or enter address", "search or enter url", "omnibox", "адресная строка", "поиск или ввод"].contains(where: { metadata.contains($0) }) {
            return (.address, .ready)
        }
        if role == "AXSearchField" || subrole == "AXSearchField" ||
            ["search", "поиск"].contains(where: { metadata.contains($0) }) {
            return (.search, .ready)
        }
        return (.singleLine, .ready)
    }

    static func prefersDirectRange(role: String) -> Bool {
        ["AXTextField", "AXSearchField", "AXTextArea"].contains(role)
    }

    static func rangeReadNeedsFallback(_ actual: String?, length: Int, expected: ((String) -> Bool)?) -> Bool {
        guard let actual, actual.utf16.count == length else { return true }
        return expected.map { !$0(actual) } ?? false
    }

    static func validRange(location: Int, length: Int, upperBound: Int? = nil) -> Bool {
        guard location >= 0, length >= 0, location <= Int.max - length else { return false }
        return upperBound.map { location + length <= $0 } ?? true
    }

    static func selectionWithinField(start: Int, end: Int, fieldStart: Int, fieldEnd: Int) -> NSRange? {
        guard fieldStart >= 0, fieldEnd >= fieldStart, start >= fieldStart, end >= start, end <= fieldEnd else { return nil }
        return NSRange(location: start - fieldStart, length: end - start)
    }

    static func soleTypedContentMayBeRead(beganEmpty: Bool, start: Int, length: Int, currentCount: Int?) -> Bool {
        beganEmpty && start == 0 && (1...49).contains(length) && currentCount == length
    }

    static func exactPrefix(_ actual: String, word: String, trailingSpace: Bool) -> Bool {
        if !trailingSpace { return actual == word }
        // HTML editors may expose a typed space as NBSP. Do not normalize any
        // other character or accept a longer/different string.
        return actual == word + " " || actual == word + "\u{00A0}"
    }

    static func canAutomaticallySwitch(kind: FieldKind, early: Bool, onSpace: Bool) -> Bool {
        // Unlabelled single-line text can be a login or identifier. Keep it
        // boundary-only. On a known address/search bar the caller must use the
        // stricter address-specific early detector, not generic confidence.
        if kind == .singleLine { return !early && onSpace }
        return early || onSpace
    }
}

/// The event tap and deferred work both run on the main run loop. A generation
/// can retry a READ only; once a write starts it can never be started again.
struct DeferredEditFence {
    enum Phase: Equatable { case idle, reading, writing, confirming, confirmed, rejected }
    private(set) var generation: UInt64 = 0
    private(set) var phase: Phase = .idle

    mutating func cancel() {
        generation &+= 1
        phase = .idle
    }
    mutating func schedule() -> UInt64? {
        guard phase == .idle else { return nil }
        phase = .reading
        return generation
    }
    func allowsRead(_ ticket: UInt64) -> Bool {
        ticket == generation && phase == .reading
    }
    mutating func beginWrite(_ ticket: UInt64) -> Bool {
        guard allowsRead(ticket) else { return false }
        phase = .writing
        return true
    }
    mutating func submitted(_ ticket: UInt64) -> Bool {
        guard ticket == generation, phase == .writing else { return false }
        phase = .confirming
        return true
    }
    func allowsConfirmation(_ ticket: UInt64) -> Bool {
        ticket == generation && phase == .confirming
    }
    mutating func finish(_ ticket: UInt64, confirmed: Bool) {
        guard ticket == generation, phase != .idle else { return }
        phase = confirmed ? .confirmed : .rejected
    }
}

struct ReplayStroke: Equatable {
    let code: UInt16
    let shifted: Bool
}

/// Maps desired characters through the actual installed layout, not a hardcoded
/// EN/RU key map. The caller supplies UCKeyTranslate; tests supply a fixture.
enum ReplayStrokeLookup {
    static func find(_ target: Character, translate: (UInt16, Bool) -> String?) -> ReplayStroke? {
        if target == " " { return ReplayStroke(code: 49, shifted: false) }
        let keys = Array(UInt16(0)..<UInt16(48)).filter { $0 != 36 } + [50]
        for shifted in [false, true] {
            for key in keys where translate(key, shifted) == String(target) {
                return ReplayStroke(code: key, shifted: shifted)
            }
        }
        return nil
    }
}
