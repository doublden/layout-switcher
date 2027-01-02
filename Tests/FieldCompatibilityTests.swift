import Foundation

@main
struct FieldCompatibilityTests {
    static func main() {
        var count = 0
        func check(_ condition: Bool, _ name: String) {
            guard condition else { fatalError("FAIL: \(name)") }
            count += 1
        }
        func classify(_ field: FieldEvidence, _ kind: FieldKind?, _ reason: FieldDiagnostic, _ name: String) {
            let result = FieldPolicy.classify(field)
            check(result.0 == kind, name + " kind")
            check(result.1 == reason, name + " reason")
        }
        classify(FieldEvidence(role: "AXTextArea", valueWritable: true), .multiline, .ready, "native editor")
        classify(FieldEvidence(role: "AXTextArea", editable: true), .multiline, .ready, "Chromium editable")
        classify(FieldEvidence(role: "AXTextField", valueWritable: true), .singleLine, .ready, "plain input")
        classify(FieldEvidence(role: "AXTextField", selectionTextWritable: true), .singleLine, .ready, "Qt selected text")
        classify(FieldEvidence(role: "AXTextField", subrole: "AXSearchField", editable: true), .search, .ready, "native search")
        classify(FieldEvidence(role: "AXSearchField", editable: true), .search, .ready, "search role")
        classify(FieldEvidence(role: "AXTextField", editable: true, hints: ["Search"]), .search, .ready, "search label")
        classify(FieldEvidence(role: "AXTextField", subrole: "AXSearchField", editable: true, hints: ["Address bar"]), .address, .ready, "address classified separately")
        classify(FieldEvidence(role: "AXTextField", editable: true, hints: ["Search or enter URL"]), .address, .ready, "omnibox label")
        classify(FieldEvidence(role: "AXTextField", subrole: "AXSecureTextField", editable: true), nil, .protected, "secure subrole")
        classify(FieldEvidence(role: "AXSecureTextField", valueWritable: true), nil, .protected, "secure role")
        classify(FieldEvidence(role: "AXTextArea", editable: true, protectedContent: true), nil, .protected, "protected content")
        classify(FieldEvidence(role: "AXTextArea", editable: false, valueWritable: true), nil, .notEditable, "explicit read-only")
        classify(FieldEvidence(role: "AXTextField", enabled: false, valueWritable: true), nil, .notEditable, "disabled")
        classify(FieldEvidence(role: "AXTextField", editable: true, readOnly: true), nil, .notEditable, "readonly")
        classify(FieldEvidence(role: "AXTextArea"), nil, .notEditable, "unknown editability")
        classify(FieldEvidence(role: "AXWebArea", editable: true), nil, .unsupportedRole, "whole webpage")
        classify(FieldEvidence(role: "AXStaticText", editable: true), nil, .unsupportedRole, "static text")
        classify(FieldEvidence(role: "AXComboBox", editable: true), nil, .unsupportedRole, "uncertain combo")
        for hint in ["Password", "One-time code", "PIN code", "Username", "Login", "Email address", "Credit card number", "CVV", "Пароль", "Логин", "Код подтверждения"] {
            classify(FieldEvidence(role: "AXTextField", editable: true, hints: [hint]), nil, .protected, hint)
        }
        check(FieldPolicy.validRange(location: 0, length: 0), "empty range")
        check(FieldPolicy.validRange(location: 7, length: 5, upperBound: 12), "exact bound")
        check(!FieldPolicy.validRange(location: 7, length: 6, upperBound: 12), "outside bound")
        check(!FieldPolicy.validRange(location: -1, length: 1), "negative offset")
        check(!FieldPolicy.validRange(location: 2, length: -1), "negative length")
        check(!FieldPolicy.validRange(location: Int.max, length: 1), "overflow")
        check(FieldPolicy.selectionWithinField(start: 55, end: 55, fieldStart: 50, fieldEnd: 90) == NSRange(location: 5, length: 0), "marker caret")
        check(FieldPolicy.selectionWithinField(start: 55, end: 57, fieldStart: 50, fieldEnd: 90) == NSRange(location: 5, length: 2), "marker selection")
        check(FieldPolicy.selectionWithinField(start: 49, end: 55, fieldStart: 50, fieldEnd: 90) == nil, "start outside editable")
        check(FieldPolicy.selectionWithinField(start: 55, end: 91, fieldStart: 50, fieldEnd: 90) == nil, "end outside editable")
        check(FieldPolicy.selectionWithinField(start: 60, end: 55, fieldStart: 50, fieldEnd: 90) == nil, "reverse marker")
        check(FieldPolicy.exactPrefix("ghbdtn", word: "ghbdtn", trailingSpace: false), "exact word")
        check(FieldPolicy.exactPrefix("ghbdtn ", word: "ghbdtn", trailingSpace: true), "space")
        check(FieldPolicy.exactPrefix("ghbdtn\u{00a0}", word: "ghbdtn", trailingSpace: true), "HTML NBSP")
        check(!FieldPolicy.exactPrefix("ghbdtn  ", word: "ghbdtn", trailingSpace: true), "additional space")
        check(!FieldPolicy.exactPrefix("ghbdtn\n", word: "ghbdtn", trailingSpace: true), "newline not space")
        check(!FieldPolicy.exactPrefix("GHBDTN ", word: "ghbdtn", trailingSpace: true), "case matters")
        check(!FieldPolicy.exactPrefix("xghbdtn", word: "ghbdtn", trailingSpace: false), "unrelated prefix")
        for kind: FieldKind in [.multiline, .singleLine, .search, .address] {
            check(FieldPolicy.canAutomaticallySwitch(kind: kind, early: false, onSpace: true), "space conversion")
            check(!FieldPolicy.canAutomaticallySwitch(kind: kind, early: false, onSpace: false), "never on Enter/Tab")
        }
        check(FieldPolicy.canAutomaticallySwitch(kind: .multiline, early: true, onSpace: false), "early rich edit")
        check(FieldPolicy.canAutomaticallySwitch(kind: .search, early: true, onSpace: false), "early explicit search")
        check(!FieldPolicy.canAutomaticallySwitch(kind: .singleLine, early: true, onSpace: false), "single line conservative")
        check(FieldPolicy.canAutomaticallySwitch(kind: .address, early: true, onSpace: false), "address early with stricter detector")
        // Test the actual edit-generation fence used by the live engine.
        var fence = DeferredEditFence()
        let first = fence.schedule()!
        check(fence.allowsRead(first), "pending renderer read")
        check(fence.allowsRead(first), "read-only retry 1")
        check(fence.allowsRead(first), "read-only retry 2")
        check(fence.schedule() == nil, "no second pending write")
        fence.cancel() // new key, focus or mouse action
        check(!fence.allowsRead(first), "stale pending work rejected")
        check(!fence.beginWrite(first), "no destructive write after focus change")
        let second = fence.schedule()!
        check(second != first, "new generation")
        check(fence.beginWrite(second), "one verified write")
        check(!fence.beginWrite(second), "no second write")
        check(!fence.allowsRead(second), "no conversion retry after write")
        check(fence.submitted(second), "submitted once")
        check(!fence.submitted(second), "duplicate submission rejected")
        check(fence.allowsConfirmation(second), "read-only confirmation")
        check(fence.allowsConfirmation(second), "confirmation retry")
        fence.finish(second, confirmed: false)
        check(fence.phase == .rejected, "uncertain edit remains rejected")
        check(!fence.beginWrite(second), "uncertain result never repeated")
        fence.cancel()
        let third = fence.schedule()!
        check(fence.beginWrite(third), "next independent verified write")
        check(fence.submitted(third), "write for next word")
        fence.finish(third, confirmed: true)
        check(fence.phase == .confirmed, "exact postcondition confirmed")
        check(!fence.allowsConfirmation(third), "no duplicate sound/confirmation")
        fence.cancel()
        let fourth = fence.schedule()!
        check(fence.beginWrite(fourth), "write before interruption")
        check(fence.submitted(fourth), "submitted before interruption")
        fence.cancel()
        fence.finish(fourth, confirmed: true)
        check(fence.phase == .idle, "stale completion cannot affect new field")
        check(!fence.allowsConfirmation(fourth), "no stale confirmation")
        let english: [UInt16: String] = [0: "a", 4: "h", 14: "e", 37: "l", 31: "o", 10: "§"]
        let word = "hello".compactMap { character in
            ReplayStrokeLookup.find(character) { code, shifted in
                english[code].map { shifted ? $0.uppercased() : $0 }
            }
        }
        check(word.map(\.code) == [4, 14, 37, 37, 31], "physical replay is not one repeated virtual A key")
        check(word.allSatisfy { !$0.shifted }, "lowercase physical replay")
        check(ReplayStrokeLookup.find("H") { code, shifted in english[code].map { shifted ? $0.uppercased() : $0 } } == ReplayStroke(code: 4, shifted: true), "uppercase modifier")
        check(ReplayStrokeLookup.find("ё") { code, shifted in code == 50 && !shifted ? "ё" : nil } == ReplayStroke(code: 50, shifted: false), "installed Russian grave key")
        check(ReplayStrokeLookup.find(" ") { _, _ in nil } == ReplayStroke(code: 49, shifted: false), "physical space")
        check(ReplayStrokeLookup.find("😀") { _, _ in nil } == nil, "unmappable character fails closed before write")
        check(ReplayStrokeLookup.find("X") { code, _ in code == 36 ? "X" : nil } == nil, "no return key in replay")
        check(FieldPolicy.soleTypedContentMayBeRead(beganEmpty: true, start: 0, length: 5, currentCount: 5), "known empty field and exact typed size")
        check(!FieldPolicy.soleTypedContentMayBeRead(beganEmpty: false, start: 0, length: 5, currentCount: 5), "never read pre-existing field")
        check(!FieldPolicy.soleTypedContentMayBeRead(beganEmpty: true, start: 1, length: 5, currentCount: 6), "never read preceding content")
        check(!FieldPolicy.soleTypedContentMayBeRead(beganEmpty: true, start: 0, length: 5, currentCount: 30), "never read unverified suffix")
        check(!FieldPolicy.soleTypedContentMayBeRead(beganEmpty: true, start: 0, length: 5, currentCount: nil), "unknown count rejected")
        check(!FieldPolicy.soleTypedContentMayBeRead(beganEmpty: true, start: 0, length: 50, currentCount: 50), "bounded maximum")
        classify(FieldEvidence(role: "AXWebArea", editable: true, explicitEditableOwner: true, boundedMarkerSelection: true), .multiline, .ready, "explicit bounded web editor")
        classify(FieldEvidence(role: "AXGroup", editable: true, explicitEditableOwner: true, boundedMarkerSelection: true), .multiline, .ready, "explicit bounded rich group")
        classify(FieldEvidence(role: "AXWebArea", editable: true, boundedMarkerSelection: true), nil, .unsupportedRole, "whole web page not editor")
        classify(FieldEvidence(role: "AXGroup", editable: true, explicitEditableOwner: true), nil, .unsupportedRole, "group without bounded marker")
        classify(FieldEvidence(role: "AXWebArea", editable: false, explicitEditableOwner: true, boundedMarkerSelection: true), nil, .unsupportedRole, "read-only web document")
        for role in ["AXTextField", "AXSearchField", "AXTextArea"] {
            check(FieldPolicy.prefersDirectRange(role: role), "field-relative range preferred: \(role)")
        }
        for role in ["AXGroup", "AXWebArea", "AXStaticText"] {
            check(!FieldPolicy.prefersDirectRange(role: role), "not an atomic text control: \(role)")
        }
        let matches: (String) -> Bool = { $0 == "hello " }
        check(!FieldPolicy.rangeReadNeedsFallback("hello ", length: 6, expected: matches), "exact range read")
        check(FieldPolicy.rangeReadNeedsFallback("zzzzzz", length: 6, expected: matches), "same-length but wrong marker text")
        check(FieldPolicy.rangeReadNeedsFallback("", length: 6, expected: matches), "empty successful range is unusable")
        check(FieldPolicy.rangeReadNeedsFallback(nil, length: 6, expected: matches), "missing range read")
        check(!FieldPolicy.rangeReadNeedsFallback("zzzzzz", length: 6, expected: nil), "generic read without expected text")
        print("Field compatibility: \(count)/\(count) checks passed")
    }
}
