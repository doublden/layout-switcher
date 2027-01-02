import AppKit
import ApplicationServices
import Carbon
import CoreGraphics

struct EngineStatus: Equatable {
    var accessibility = false
    var inputMonitoring = false
    var postingEvents = false
    var layoutsReady = false
    var secureInput = false
    var statisticalModelReady = false
    var running = false
    var language: LayoutLanguage? = nil
    var message = ""
    var fieldDiagnostic: FieldDiagnostic = .uninspected
}

enum SwitchHotkey: String, CaseIterable, Codable {
    case controlShiftSpace
    case optionTap
}

enum ExceptionMatch: String, CaseIterable, Codable {
    case exact
    case prefix
    case contains
}

/// Only user-entered rules are persisted by the controller; typing is never logged.
struct ExceptionRule: Identifiable, Codable, Equatable {
    var id: UUID
    var text: String
    var match: ExceptionMatch

    init(id: UUID = UUID(), text: String, match: ExceptionMatch) {
        self.id = id
        self.text = text
        self.match = match
    }
}

private struct KeyboardLayout {
    let source: TISInputSource
    let id: String
    let language: LayoutLanguage
    let data: CFData

    init?(_ source: TISInputSource) {
        guard let idPointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID),
              let langsPointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages),
              let dataPointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let langs = Unmanaged<CFArray>.fromOpaque(langsPointer).takeUnretainedValue() as NSArray
        let codes = langs.compactMap { $0 as? String }
        let language: LayoutLanguage
        if codes.contains(where: { $0 == "ru" || $0.hasPrefix("ru-") }) { language = .russian }
        else if codes.contains(where: { $0 == "en" || $0.hasPrefix("en-") }) { language = .english }
        else { return nil }
        self.language = language
        self.source = source
        self.id = Unmanaged<CFString>.fromOpaque(idPointer).takeUnretainedValue() as String
        self.data = Unmanaged<CFData>.fromOpaque(dataPointer).takeUnretainedValue()
    }

    func character(key: CGKeyCode, flags: CGEventFlags) -> String? {
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var state: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 8)
        var modifiers: UInt32 = 0
        if flags.contains(.maskShift) { modifiers |= UInt32(shiftKey >> 8) }
        if flags.contains(.maskAlphaShift) { modifiers |= UInt32(alphaLock >> 8) }
        let result = UCKeyTranslate(layout, key, UInt16(kUCKeyActionDown), modifiers,
                                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                    &state, chars.count, &length, &chars)
        guard result == noErr, state == 0, length == 1 else { return nil }
        return String(utf16CodeUnits: chars, count: length)
    }

    // Replay the actual target-layout keys as well as the Unicode payload:
    // some browser and Qt/Electron editors use the physical virtual key code.
    func stroke(for character: Character) -> (CGKeyCode, CGEventFlags)? {
        guard let stroke = ReplayStrokeLookup.find(character, translate: { code, shifted in
            self.character(key: CGKeyCode(code), flags: shifted ? .maskShift : [])
        }) else { return nil }
        return (CGKeyCode(stroke.code), stroke.shifted ? .maskShift : [])
    }
}

private struct TypedWord {
    var focus: TextFocus
    let from: KeyboardLayout
    let to: KeyboardLayout
    var original: String
    var converted: String
    // After an early or manual conversion, keep collecting the remainder in
    // the new layout but never automatically switch this word a second time.
    var autoLocked = false
    var end: CFIndex { focus.caret + original.utf16.count }
}

private struct LastWord {
    let word: TypedWord
    let corrected: Bool
    let date: Date
}

final class KeyboardEngine {
    private let recognizer = SystemWordRecognizer()
    private let fields = AXFieldAccess()
    private var pendingCorrection: DispatchWorkItem?
    private var pendingConfirmation: DispatchWorkItem?
    private var correctionFence = DeferredEditFence()
    private var fieldDiagnostic: FieldDiagnostic = .uninspected {
        didSet {
            #if LAYOUT_SWITCHER_QA
            qaCount("field." + fieldDiagnostic.rawValue)
            #endif
        }
    }
    #if LAYOUT_SWITCHER_QA
    private var qaCounters: [String: Int] = [:]
    private var qaRunning = false
    private var qaDirectory: URL { Bundle.main.bundleURL.deletingLastPathComponent() }
    private func qaCount(_ key: String) { qaCounters[key, default: 0] += 1 }
    private func qaFlush() {
        let snapshot: [String: Any] = ["counts": qaCounters, "running": status.running,
            "permissions": status.accessibility && status.inputMonitoring && status.postingEvents,
            "layout": status.language?.rawValue ?? "", "diagnostic": fieldDiagnostic.rawValue,
            "qaRunning": qaRunning, "scenario": qaScenario]
        if let data = try? JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys]) {
            try? data.write(to: qaDirectory.appendingPathComponent(".qa-counters.json"), options: .atomic)
        }
    }

    // Independent input generator: it must not call the adapter under test
    // to decide whether a known synthetic field may receive the fixture keys.
    private let qaMarker: Int64 = 0x4C535741514141
    private var qaScenario = ""
    private func qaAttr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
    private func qaElement(_ raw: CFTypeRef?, pid: pid_t) -> AXUIElement? {
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeBitCast(raw, to: AXUIElement.self)
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return nil }
        _ = AXUIElementSetMessagingTimeout(element, 0.1)
        return element
    }
    private func qaFocus(_ pid: pid_t) -> AXUIElement? {
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, 0.1)
        if let raw = qaElement(qaAttr(root, kAXFocusedUIElementAttribute), pid: pid) { return raw }
        let system = AXUIElementCreateSystemWide()
        _ = AXUIElementSetMessagingTimeout(system, 0.1)
        return qaElement(qaAttr(system, kAXFocusedUIElementAttribute), pid: pid)
    }

    /// QA-only fixed scenarios. No arbitrary text, destinations or arguments.
    private func qaRequest() {
        let request = qaDirectory.appendingPathComponent(".qa-request")
        guard !qaRunning, let rawID = try? String(contentsOf: request, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: request)
        qaCounters.removeAll(keepingCapacity: true)
        let parts = rawID.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        let id = String(parts.first ?? "")
        let location: CGEventTapLocation = parts.count >= 2 && parts[1] == "session" ? .cgSessionEventTap : .cghidEventTap
        // Longer fixed regression cases use a separate narrowly scoped driver.
        // The third component selects one of the explicitly supported apps.
        if id.hasPrefix("regression-") {
            qaRunRegression(id: id, parts: parts.map(String.init), location: location)
            return
        }
        // The optional fixed test target only selects the verified local Comet
        // fixture. It never accepts arbitrary app IDs or URLs.
        let selectComet = parts.count == 3 && parts[2] == "comet"
        let fields: [String: (String, String)] = [
            "textarea": ("Многострочное поле (textarea)", "multi"),
            "input": ("Однострочное поле (text)", "plain"),
            "search": ("Поле поиска (search)", "search"),
            "rich": ("Редактор (contenteditable)", "rich"),
            "native-rich": ("Редактор без явной ARIA-роли", "native"),
            "plain-edit": ("Редактор (plaintext-only)", "plain-edit"),
            "native": ("", ""),
            "address": ("", "")
        ]
        let ruToEn = id.hasPrefix("ru-en-")
        let enToRu = id.hasPrefix("en-ru-")
        // Two fixed regression scenarios; still no user-supplied strings.
        let dogsitter = id == "ru-en-address-dogsitter"
        let shortNo = id == "en-ru-textarea-no"
        let target = dogsitter ? "address" : shortNo ? "textarea" : (ruToEn || enToRu ? String(id.dropFirst(6)) : "")
        guard (ruToEn || enToRu), let (label, domID) = fields[target],
              parts.count <= 3, parts.count < 3 || selectComet,
              parts.count == 1 || ["session","hid"].contains(String(parts[1])) else {
            qaCount("qa.reject.scenario"); return
        }
        qaScenario = id + (location == .cgSessionEventTap ? ":session" : ":hid")
        guard status.accessibility, status.postingEvents, !IsSecureEventInputEnabled() else {
            qaCount("qa.reject.permissions"); return
        }
        let currentApp = NSWorkspace.shared.frontmostApplication
        let candidateApp = selectComet ? NSRunningApplication.runningApplications(withBundleIdentifier: "ai.perplexity.comet").first : currentApp
        guard let app = candidateApp else { qaCount("qa.reject.front"); return }
        let pid = app.processIdentifier
        let native = target == "native"
        let browser = ["ai.perplexity.comet", "com.google.Chrome", "com.apple.Safari", "org.mozilla.firefox"].contains(app.bundleIdentifier ?? "")
        guard native ? app.bundleIdentifier == "com.apple.TextEdit" : browser else { qaCount("qa.reject.app"); return }
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, 0.1)
        guard let window = qaElement(qaAttr(root, kAXFocusedWindowAttribute), pid: pid) ??
                    qaElement(qaAttr(root, kAXMainWindowAttribute), pid: pid) else { qaCount("qa.reject.window"); return }
        let title = qaAttr(window, kAXTitleAttribute) as? String ?? ""
        guard native ? title.contains("LayoutSwitcher-QA") :
            title.contains("Layout Switcher") && title.contains("локальная проверка браузеров") else {
            qaCount("qa.reject.title"); return
        }
        guard let focus = qaFocus(pid) else { qaCount("qa.reject.focus"); return }
        let role = qaAttr(focus, kAXRoleAttribute) as? String ?? ""
        let subrole = qaAttr(focus, kAXSubroleAttribute) as? String ?? ""
        guard !subrole.lowercased().contains("secure"), !role.lowercased().contains("secure") else {
            qaCount("qa.reject.secure"); return
        }
        let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, "AXDOMIdentifier"].compactMap { qaAttr(focus,$0) as? String }
        if native {
            guard role == "AXTextArea" else { qaCount("qa.reject.nativeRole"); return }
        } else if target == "address" {
            guard ["AXTextField","AXSearchField"].contains(role),
                labels.contains(where: { let value = $0.lowercased(); return value.contains("address") || value.contains("адресная строка") }) else {
                qaCount("qa.reject.addressRole"); return
            }
        } else {
            guard labels.contains(label) || labels.contains(domID) else { qaCount("qa.reject.label"); return }
        }
        // Read only our verified synthetic field, before any keys are posted.
        let emptyValue = (qaAttr(focus, kAXValueAttribute) as? String) == ""
        let emptyCount = (qaAttr(focus, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue == 0
        guard emptyValue || emptyCount else { qaCount("qa.reject.nonempty"); return }
        // Only the already verified local fixture with an empty field can be
        // activated. Every key is still gated on frontmost PID and focus.
        if selectComet && currentApp?.processIdentifier != pid {
            guard app.activate(options: []) else { qaCount("qa.reject.activation"); return }
            qaCount("qa.activatedFixture")
        }
        let language: LayoutLanguage = ruToEn ? .russian : .english
        guard let current = currentLayout(),
              let sourceLayout = current.language == language ? current : counterpart(to: current),
              TISSelectInputSource(sourceLayout.source) == noErr,
              let source = CGEventSource(stateID: .hidSystemState) else { qaCount("qa.reject.layout"); return }
        let keys: [Int]
        if dogsitter {
            // No space or Enter: verify actual mid-word switching in the omnibox.
            keys = [kVK_ANSI_D,kVK_ANSI_O,kVK_ANSI_G,kVK_ANSI_S,kVK_ANSI_I,kVK_ANSI_T,kVK_ANSI_T,kVK_ANSI_E,kVK_ANSI_R]
        } else if shortNo {
            keys = [kVK_ANSI_Y,kVK_ANSI_J,kVK_Space]
        } else {
            keys = (ruToEn ? [kVK_ANSI_H,kVK_ANSI_E,kVK_ANSI_L,kVK_ANSI_L,kVK_ANSI_O] :
                [kVK_ANSI_G,kVK_ANSI_H,kVK_ANSI_B,kVK_ANSI_D,kVK_ANSI_T,kVK_ANSI_N]) + [kVK_Space]
        }
        let series = keys.map(CGKeyCode.init)
        clearContext()
        qaRunning = true
        qaCount("qa.started")
        for (index, key) in series.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300 + index * 240)) { [weak self] in
                guard let self, self.qaRunning else { return }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      let current = self.qaFocus(pid), CFEqual(current, focus), !IsSecureEventInputEnabled(),
                      let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else {
                    self.qaRunning = false
                    self.qaCount("qa.aborted")
                    self.qaFlush()
                    return
                }
                down.flags = []; up.flags = []
                down.setIntegerValueField(.eventSourceUserData, value: self.qaMarker)
                up.setIntegerValueField(.eventSourceUserData, value: self.qaMarker)
                down.post(tap: location); up.post(tap: location)
                self.qaCount("qa.posted")
                if index == series.count - 1 { self.qaRunning = false; self.qaCount("qa.completed"); self.qaFlush() }
            }
        }
    }

    private func qaRunRegression(id: String, parts: [String], location: CGEventTapLocation) {
        let names = ["long-en", "long-ru", "long-mixed", "fast-mixed", "correct-en", "correct-ru", "short-mixed", "travel", "technical", "everyday", "culture", "typo", "correct-mixed", "chat-short-ru", "chat-short-en", "chat-short-correct", "chat-short-phrase"]
        guard parts.count == 3, ["hid", "session"].contains(parts[1]),
              let name = names.first(where: { id.hasPrefix("regression-" + $0 + "-") }),
              let plan = QARegression.plan(name), status.running, status.accessibility, status.postingEvents,
              !IsSecureEventInputEnabled() else { qaCount("qa.reject.regression"); return }
        let fieldName = String(id.dropFirst(("regression-" + name + "-").count))
        let browserIDs = ["comet":"ai.perplexity.comet", "chrome":"com.google.Chrome", "safari":"com.apple.Safari"]
        let nativeIDs = ["textedit":"com.apple.TextEdit", "notes":"com.apple.Notes", "mail":"com.apple.mail",
                         "whatsapp":"net.whatsapp.WhatsApp", "max":"ru.oneme.desktop", "messages":"com.apple.MobileSMS",
                         "telegram":"ru.keepcoder.Telegram", "chatgpt":"com.openai.codex"]
        let appName = parts[2]
        let browser = browserIDs[appName] != nil
        guard let bundleID = browserIDs[appName] ?? nativeIDs[appName],
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            qaCount("qa.reject.app"); return
        }
        qaScenario = id + ":" + appName
        let pid = app.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, 0.1)
        guard let window = qaElement(qaAttr(root, kAXFocusedWindowAttribute), pid: pid) ??
                    qaElement(qaAttr(root, kAXMainWindowAttribute), pid: pid),
              let focus = qaFocus(pid) else { qaCount("qa.reject.focus"); return }
        let title = qaAttr(window, kAXTitleAttribute) as? String ?? ""
        let role = qaAttr(focus, kAXRoleAttribute) as? String ?? ""
        let subrole = qaAttr(focus, kAXSubroleAttribute) as? String ?? ""
        guard ["AXTextArea", "AXTextField", "AXSearchField", "AXGroup", "AXWebArea"].contains(role),
              !subrole.lowercased().contains("secure"), !role.lowercased().contains("secure"),
              !subrole.lowercased().contains("password") else { qaCount("qa.reject.role"); return }
        let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, "AXDOMIdentifier"].compactMap { qaAttr(focus,$0) as? String }
        let browserFields = ["textarea":("Многострочное поле (textarea)","multi"), "input":("Однострочное поле (text)","plain"),
                             "search":("Поле поиска (search)","search"), "rich":("Редактор (contenteditable)","rich"),
                             "native-rich":("Редактор без явной ARIA-роли","native"), "plain-edit":("Редактор (plaintext-only)","plain-edit")]
        let markerText = "LayoutSwitcherQA20270102 "
        let prefix: String
        if browser {
            guard title.contains("Layout Switcher"), title.contains("локальная проверка браузеров"),
                  let label = browserFields[fieldName], labels.contains(label.0) || labels.contains(label.1),
                  (qaAttr(focus, kAXValueAttribute) as? String) == "" ||
                  (qaAttr(focus, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue == 0 else {
                qaCount("qa.reject.fixture"); return
            }
            prefix = ""
        } else if appName == "textedit" {
            guard fieldName == "document", title.contains("LayoutSwitcher-QA"), role == "AXTextArea",
                  (qaAttr(focus, kAXValueAttribute) as? String) == "" ||
                  (qaAttr(focus, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue == 0 else {
                qaCount("qa.reject.fixture"); return
            }
            prefix = ""
        } else {
            // A native editor/composer is armed ONLY by a marker pasted into
            // the newly created, empty test field using the UI. Require exact
            // value and caret at its end; never type into existing content.
            guard fieldName == "draft", role == "AXTextArea" || role == "AXTextField",
                  let value = qaAttr(focus, kAXValueAttribute) as? String,
                  value == markerText || value == markerText + "\n",
                  let rawRange = qaAttr(focus, kAXSelectedTextRangeAttribute),
                  CFGetTypeID(rawRange) == AXValueGetTypeID() else { qaCount("qa.reject.marker"); return }
            var r = CFRange()
            let axRange = unsafeBitCast(rawRange, to: AXValue.self)
            guard AXValueGetValue(axRange, .cfRange, &r), r.length == 0, r.location == value.utf16.count else {
                qaCount("qa.reject.caret"); return
            }
            prefix = value
        }
        guard let existing = currentLayout(), let other = counterpart(to: existing),
              let source = CGEventSource(stateID: .hidSystemState) else { qaCount("qa.reject.layout"); return }
        let layouts = [existing.language: existing, other.language: other]
        // Prebuild all physical keys; only fixed corpus text is accepted.
        var runs: [(KeyboardLayout, [(CGKeyCode, CGEventFlags, Bool)])] = []
        for paragraph in plan.paragraphs {
            guard let start = layouts[paragraph.start], let intended = layouts[paragraph.intended] else { qaCount("qa.reject.layout"); return }
            var keys: [(CGKeyCode, CGEventFlags, Bool)] = []
            for char in paragraph.text {
                guard char != "\n", char != "\t", let (key, flags) = intended.stroke(for: char),
                      key != kVK_Return, key != kVK_Tab, key != kVK_ANSI_KeypadEnter else {
                    qaCount("qa.reject.stroke"); return
                }
                keys.append((key, flags, char == " "))
            }
            runs.append((start, keys))
        }
        guard app.activate(options: []) || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            qaCount("qa.reject.activation"); return
        }
        qaRunning = true
        qaCount("qa.started")
        let expected = (prefix + plan.expected).replacingOccurrences(of: "\u{00a0}", with: " ")
        // No raw contents in the result files: only counts, equality and word
        // accuracy. All values are read from the verified synthetic field.
        func sameFocus() -> Bool {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  !IsSecureEventInputEnabled(), let current = self.qaFocus(pid) else { return false }
            return CFEqual(current, focus)
        }
        func abort() {
            self.qaRunning = false
            self.qaCount("qa.aborted")
            self.qaFlush()
        }
        func finish() {
            guard self.qaRunning else { return }
            guard sameFocus() else { abort(); return }
            self.qaCounters["qa.result.expectedUTF16"] = expected.utf16.count
            if let raw = self.qaAttr(focus, kAXValueAttribute) as? String {
                let actual = raw.replacingOccurrences(of: "\u{00a0}", with: " ")
                self.qaCounters["qa.result.actualUTF16"] = actual.utf16.count
                self.qaCounters["qa.result.exact"] = actual == expected ? 1 : 0
                let a = actual.split(whereSeparator: \.isWhitespace), e = expected.split(whereSeparator: \.isWhitespace)
                self.qaCounters["qa.result.expectedWords"] = e.count
                self.qaCounters["qa.result.actualWords"] = a.count
                self.qaCounters["qa.result.matchingWords"] = zip(a,e).filter { $0.0 == $0.1 }.count
            } else { self.qaCount("qa.result.unavailable") }
            self.qaRunning = false
            self.qaCount("qa.completed")
            self.qaFlush()
        }
        func run(_ paragraph: Int, _ index: Int) {
            guard self.qaRunning else { return }
            guard sameFocus() else { abort(); return }
            if paragraph >= runs.count {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(650), execute: finish)
                return
            }
            let (start, keys) = runs[paragraph]
            if index == -1 {
                self.clearContext()
                guard TISSelectInputSource(start.source) == noErr else { abort(); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) { run(paragraph, 0) }
                return
            }
            if index == keys.count {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(550)) { run(paragraph + 1, -1) }
                return
            }
            let (key, flags, space) = keys[index]
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { abort(); return }
            for event in [down, up] {
                event.flags = flags
                event.setIntegerValueField(.eventSourceUserData, value: self.qaMarker)
                event.post(tap: location)
            }
            self.qaCount("qa.posted")
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(space ? plan.boundaryPause : plan.interval)) { run(paragraph, index + 1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) { run(0, -1) }
    }
    #endif
    private lazy var detector = LayoutDetector(knownWord: { [weak self] word, language in
        self?.recognizer.isKnown(word, language: language)
    })
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var pollTimer: Timer?
    private var word: TypedWord?
    private var last: LastWord?
    private var boundary = false
    private var previousPID: pid_t = 0
    private var preferredSources = [LayoutLanguage: String]()
    private var optionPress: (key: CGKeyCode, date: Date)?
    private let marker: Int64 = 0x4C535749544348
    private let mandatoryExclusions: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
        "com.microsoft.VSCode", "com.apple.dt.Xcode", "com.todesktop.230313mzl4w4u92",
        "com.jetbrains.intellij", "com.jetbrains.pycharm", "com.jetbrains.WebStorm",
        "com.apple.systempreferences", "com.apple.SecurityAgent", "com.apple.loginwindow",
        "com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "com.apple.finder", "com.apple.keychainaccess"
    ]
    var excludedBundleIDs: Set<String> = [] {
        didSet { clearContext() }
    }
    var enabled = true {
        didSet {
            if enabled != oldValue {
                clearContext()
                updateService()
            }
        }
    }
    var earlySwitching = true {
        didSet { if oldValue != earlySwitching { clearContext() } }
    }
    var hotkey: SwitchHotkey = .controlShiftSpace {
        didSet { if oldValue != hotkey { clearContext() } }
    }
    var exceptionRules: [ExceptionRule] = [] {
        didSet { clearContext() }
    }
    var manualWhenPaused = false {
        didSet {
            if oldValue != manualWhenPaused {
                clearContext()
                updateService()
            }
        }
    }
    private var monitoringEnabled: Bool { enabled || manualWhenPaused }
    var onStatus: ((EngineStatus) -> Void)?
    var onAutomaticSwitch: (() -> Void)?
    var onSwitch: (() -> Void)?
    private(set) var status = EngineStatus()

    func start() {
        recognizer.prepare()
        // The first key event must not pay for loading a language model.
        _ = detector
        if pollTimer == nil {
            let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                self?.updateService()
                #if LAYOUT_SWITCHER_QA
                self?.qaRequest()
                self?.qaFlush()
                #endif
            }
            pollTimer = timer
            // The status-item popover and menu tracking use other run-loop
            // modes. Keep permission/tap recovery and QA polling live there.
            RunLoop.main.add(timer, forMode: .common)
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(focusChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        }
        updateService()
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        removeTap()
        clearContext()
        publish(access: AXIsProcessTrusted(), monitor: CGPreflightListenEventAccess(),
                posting: CGPreflightPostEventAccess(), layout: currentLayout(),
                layoutsReady: layoutPairReady(), secure: IsSecureEventInputEnabled(), message: "Остановлено")
    }

    @objc private func wake() {
        clearContext()
        removeTap()
        updateService()
    }

    @objc private func focusChanged() { clearContext() }

    func refreshPermissions(request: Bool) {
        if request {
            // Ask only for permissions required by this application; macOS owns the approval flow.
            if !AXIsProcessTrusted() {
                let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            }
            if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
            if !CGPreflightPostEventAccess() { _ = CGRequestPostEventAccess() }
        }
        updateService(reinstallDisabledTap: true)
    }

    private func publish(access: Bool, monitor: Bool, posting: Bool, layout: KeyboardLayout?,
                         layoutsReady: Bool, secure: Bool, message: String) {
        let running = tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false
        let next = EngineStatus(accessibility: access, inputMonitoring: monitor, postingEvents: posting,
                                layoutsReady: layoutsReady, secureInput: secure,
                                statisticalModelReady: detector.hasStatisticalModel, running: running,
                                language: layout?.language, message: message, fieldDiagnostic: fieldDiagnostic)
        if next != status {
            status = next
            onStatus?(next)
        }
    }

    private func updateService(reinstallDisabledTap: Bool = false) {
        if let last, Date().timeIntervalSince(last.date) > 8 { self.last = nil }
        let secure = IsSecureEventInputEnabled()
        if secure { clearContext() }
        let access = AXIsProcessTrusted()
        let monitor = CGPreflightListenEventAccess()
        let posting = CGPreflightPostEventAccess()
        let layout = currentLayout()
        let pairReady = layout.map { counterpart(to: $0) != nil } ?? false
        func report(_ message: String) {
            publish(access: access, monitor: monitor, posting: posting, layout: layout,
                    layoutsReady: pairReady, secure: secure, message: message)
        }
        guard monitoringEnabled else {
            removeTap()
            report("Выключено")
            return
        }
        guard access && monitor && posting else {
            removeTap()
            var missing: [String] = []
            if !access { missing.append("универсальный доступ") }
            if !monitor { missing.append("мониторинг ввода") }
            if !posting { missing.append("отправка событий клавиатуры") }
            report("Нет доступа: " + missing.joined(separator: ", "))
            return
        }
        guard pairReady else {
            removeTap()
            report(layout == nil ? "Выберите русскую или английскую раскладку" : "Добавьте вторую раскладку в настройках клавиатуры")
            return
        }
        // The Check button retries a disconnected or disabled event tap, but
        // doesn't discard a healthy one (and its current word) unnecessarily.
        if reinstallDisabledTap, let tap, !CGEvent.tapIsEnabled(tap: tap), !secure { removeTap() }
        if tap == nil { installTap() }
        if let tap, !CGEvent.tapIsEnabled(tap: tap), !secure {
            clearContext()
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        let active = tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false
        if secure { report("Защищённый ввод — пауза") }
        else if !active { report("Не удалось подключить ввод; проверьте доступы или перезапустите программу") }
        else if !enabled { report("Автопереключение выключено; доступно ручное") }
        else if !detector.hasStatisticalModel { report("Статистическая модель недоступна; работает ограниченный анализатор") }
        else { report("Автопереключение готово") }
    }

    private func installTap() {
        let kinds: [CGEventType] = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let callback: CGEventTapCallBack = { proxy, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let engine = Unmanaged<KeyboardEngine>.fromOpaque(info).takeUnretainedValue()
            return engine.handle(proxy: proxy, type: type, event: event)
        }
        guard let newTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                             options: .defaultTap, eventsOfInterest: mask, callback: callback,
                                             userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0) else { return }
        tap = newTap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
    }

    private func removeTap() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        tap = nil
        runLoopSource = nil
        clearContext()
    }

    private func cancelDeferred() {
        correctionFence.cancel()
        pendingCorrection?.cancel()
        pendingCorrection = nil
        if pendingConfirmation != nil {
            pendingConfirmation?.cancel()
            pendingConfirmation = nil
            // No further edits are permitted based on an unconfirmed write.
            word = nil
            last = nil
            boundary = false
            fieldDiagnostic = .editUnconfirmed
        }
    }

    private func clearContext(allowNext: Bool = false) {
        cancelDeferred()
        word = nil
        last = nil
        boundary = allowNext
        optionPress = nil
    }

    private func currentLayout() -> KeyboardLayout? {
        guard let unmanaged = TISCopyCurrentKeyboardInputSource() else { return nil }
        return KeyboardLayout(unmanaged.takeRetainedValue())
    }

    private func counterpart(to layout: KeyboardLayout) -> KeyboardLayout? {
        let other: LayoutLanguage = layout.language == .english ? .russian : .english
        preferredSources[layout.language] = layout.id
        guard let sources = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource] else { return nil }
        let choices = sources.compactMap(KeyboardLayout.init).filter { $0.language == other }
        return choices.first { $0.id == preferredSources[other] } ?? choices.first
    }

    private func layoutPairReady() -> Bool {
        currentLayout().map { counterpart(to: $0) != nil } ?? false
    }

    private func excluded(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return true }
        if mandatoryExclusions.contains(id) || excludedBundleIDs.contains(id) { return true }
        let lower = id.lowercased()
        return lower.hasPrefix("com.jetbrains.") || lower.contains("1password") || lower.contains("keepass") || lower.contains("bitwarden")
    }

    private func focusedSelection() -> (focus: TextFocus, length: CFIndex)? {
        guard !IsSecureEventInputEnabled() else { fieldDiagnostic = .protected; return nil }
        guard let app = NSWorkspace.shared.frontmostApplication, !excluded(app) else { return nil }
        let result = fields.selection(in: app.processIdentifier)
        fieldDiagnostic = fields.diagnostic
        return result
    }

    private func trackingFocus() -> TextFocus? {
        guard !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication,
              !excluded(app) else { return nil }
        let result = fields.trackingSelection(in: app.processIdentifier)
        fieldDiagnostic = fields.diagnostic
        return result?.focus
    }

    private func focusedText() -> TextFocus? {
        guard let selection = focusedSelection(), selection.length == 0 else { return nil }
        return selection.focus
    }

    private func stillFocused(_ focus: TextFocus, app: NSRunningApplication) -> Bool {
        app.processIdentifier == focus.pid && fields.stillFocused(focus)
    }

    private func textInRange(_ focus: TextFocus, length: Int) -> String? {
        let result = fields.read(focus, length: length)
        if result == nil { fieldDiagnostic = .rangeUnavailable }
        return result
    }

    private func startsAtBoundary(_ focus: TextFocus) -> Bool {
        guard focus.caret > 0 else { return focus.caret == 0 }
        if boundary { return true }
        guard let previous = textInRange(focus.at(focus.caret - 1), length: 1), !previous.isEmpty else { return false }
        return previous.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    private func anchored(_ candidate: TypedWord, displayed: String, trailingSpace: Bool) -> TypedWord? {
        if candidate.focus.coordinate != .unresolved { return candidate }
        let length = displayed.utf16.count + (trailingSpace ? 1 : 0)
        guard let current = focusedText(), current.sameElement(as: candidate.focus), current.caret >= length else { return nil }
        var output = candidate
        output.focus = current.at(current.caret - length)
        output.focus.beganEmpty = false
        // A tentative word never assumes that it began on a boundary.
        // Check the preceding unit and exact typed range before any mutation.
        if output.focus.caret > 0 {
            guard let previous = textInRange(output.focus.at(output.focus.caret - 1), length: 1),
                  previous.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) else { return nil }
        }
        return output
    }

    private func verified(_ candidate: TypedWord, displayed: String, trailingSpace: Bool) -> Bool {
        guard let focus = focusedText(), focus.sameField(as: candidate.focus),
              focus.caret == candidate.focus.caret + displayed.utf16.count + (trailingSpace ? 1 : 0) else {
            fieldDiagnostic = .caretMismatch
            #if LAYOUT_SWITCHER_QA
            qaCount("verify.caretMismatch")
            #endif
            return false
        }
        let length = displayed.utf16.count + (trailingSpace ? 1 : 0)
        let exact: (String) -> Bool = { FieldPolicy.exactPrefix($0, word: displayed, trailingSpace: trailingSpace) }
        guard let actual = fields.read(candidate.focus, length: length, expected: exact) else {
            fieldDiagnostic = .rangeUnavailable
            #if LAYOUT_SWITCHER_QA
            qaCount("verify.rangeUnavailable")
            #endif
            return false
        }
        guard exact(actual), !IsSecureEventInputEnabled() else {
            fieldDiagnostic = .rangeUnavailable
            #if LAYOUT_SWITCHER_QA
            qaCount("verify.textMismatch")
            #endif
            return false
        }
        fieldDiagnostic = .ready
        return true
    }

    /// Renderer accessibility snapshots may lag a delivered key. Always pass
    /// the original input through first, then verify the actual document after
    /// a short quiet interval. New key/focus/mouse events cancel pending edits.
    private func queueAutomatic(_ candidate: TypedWord, trailingSpace: Bool, attempt: Int = 0) {
        let generation: UInt64
        if attempt == 0 {
            guard let ticket = correctionFence.schedule() else { return }
            generation = ticket
        } else {
            generation = correctionFence.generation
            guard correctionFence.allowsRead(generation) else { return }
        }
        #if LAYOUT_SWITCHER_QA
        qaCount(attempt == 0 ? "edit.planned" : "edit.readRetry")
        #endif
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.correctionFence.allowsRead(generation) else { return }
            self.pendingCorrection = nil
            guard self.enabled, self.monitoringEnabled, !IsSecureEventInputEnabled(),
                  self.currentLayout()?.id == candidate.from.id,
                  self.fields.stillFocused(candidate.focus) else { return }
            guard let anchored = self.anchored(candidate, displayed: candidate.original, trailingSpace: trailingSpace),
                  self.verified(anchored, displayed: candidate.original, trailingSpace: trailingSpace) else {
                // Retry ONLY a read-only verification, never an attempted edit.
                if attempt < 2 { self.queueAutomatic(candidate, trailingSpace: trailingSpace, attempt: attempt + 1) }
                else { self.correctionFence.finish(generation, confirmed: false) }
                return
            }
            guard self.correctionFence.beginWrite(generation) else { return }
            #if LAYOUT_SWITCHER_QA
            self.qaCount("edit.verified")
            #endif
            self.word = nil
            self.last = nil
            self.boundary = false
            guard self.replace(anchored, current: anchored.original, target: anchored.converted,
                               layout: anchored.to, trailingSpace: trailingSpace, proxy: nil),
                  self.correctionFence.submitted(generation) else {
                self.correctionFence.finish(generation, confirmed: false)
                return
            }
            #if LAYOUT_SWITCHER_QA
            self.qaCount("edit.submitted")
            #endif
            self.confirmReplacement(anchored, corrected: true, trailingSpace: trailingSpace,
                                    automatic: true, generation: generation)
        }
        pendingCorrection = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(attempt == 0 ? 32 : 45), execute: work)
    }

    private func confirmReplacement(_ candidate: TypedWord, corrected: Bool, trailingSpace: Bool,
                                    automatic: Bool, generation: UInt64, attempt: Int = 0) {
        let displayed = corrected ? candidate.converted : candidate.original
        let layout = corrected ? candidate.to : candidate.from
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.correctionFence.allowsConfirmation(generation) else { return }
            self.pendingConfirmation = nil
            if self.verified(candidate, displayed: displayed, trailingSpace: trailingSpace),
               self.currentLayout()?.id == layout.id {
                self.correctionFence.finish(generation, confirmed: true)
                self.fieldDiagnostic = .switched
                if trailingSpace {
                    self.last = LastWord(word: candidate, corrected: corrected, date: Date())
                    self.boundary = true
                } else {
                    self.word = TypedWord(focus: candidate.focus, from: layout, to: corrected ? candidate.from : candidate.to,
                                          original: displayed, converted: corrected ? candidate.original : candidate.converted, autoLocked: true)
                }
                self.notifySwitch(automatic: automatic)
            } else if attempt < 2, self.fields.stillFocused(candidate.focus) {
                self.confirmReplacement(candidate, corrected: corrected, trailingSpace: trailingSpace,
                                        automatic: automatic, generation: generation, attempt: attempt + 1)
            } else {
                self.correctionFence.finish(generation, confirmed: false)
                self.fieldDiagnostic = .editUnconfirmed
                self.word = nil
                self.last = nil
            }
        }
        pendingConfirmation = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25 + attempt * 20), execute: work)
    }

    private func isLetter(_ value: String, in language: LayoutLanguage) -> Bool {
        guard value.unicodeScalars.count == 1, let c = value.unicodeScalars.first else { return false }
        switch language {
        case .english: return (65...90).contains(c.value) || (97...122).contains(c.value)
        case .russian: return (0x410...0x44F).contains(c.value) || c.value == 0x401 || c.value == 0x451
        }
    }

    private func isInputCharacter(_ value: String, in language: LayoutLanguage) -> Bool {
        if isLetter(value, in: language) { return true }
        // Some Latin punctuation keys are Russian letters (e.g. cgfcb,j -> спасибо).
        return language == .english && value.count == 1 && #"[]{};'":,<>.`~"#.contains(value)
    }

    private func protectedByRule(_ candidate: TypedWord, early: Bool) -> Bool {
        let variants = [candidate.original.lowercased(), candidate.converted.lowercased()]
        return exceptionRules.contains { rule in
            let token = rule.text.lowercased()
            guard !token.isEmpty, token.unicodeScalars.count <= 64,
                  !token.unicodeScalars.contains(where: {
                      CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
                  }) else { return false }
            return variants.contains { variant in
                switch rule.match {
                case .exact:
                    return variant == token || (early && token.hasPrefix(variant))
                case .prefix:
                    return variant.hasPrefix(token) || (early && token.hasPrefix(variant))
                case .contains:
                    return variant.contains(token)
                }
            }
        }
    }

    private func notifySwitch(automatic: Bool) {
        // Audio and other UI work must not delay the synchronous event tap.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onSwitch?()
            if automatic { self.onAutomaticSwitch?() }
        }
    }

    private func handleModifiers(proxy: CGEventTapProxy, event: CGEvent) {
        guard hotkey == .optionTap else { optionPress = nil; return }
        let key = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let isOptionKey = key == CGKeyCode(kVK_Option) || key == CGKeyCode(kVK_RightOption)
        guard isOptionKey, !flags.contains(.maskCommand), !flags.contains(.maskControl),
              !flags.contains(.maskShift) else { optionPress = nil; return }
        if flags.contains(.maskAlternate) {
            // Pressing both Option keys, or a duplicate modifier event, is not a tap.
            if optionPress == nil { optionPress = (key, Date()) }
            else { optionPress = nil }
        } else {
            let prior = optionPress
            optionPress = nil
            if let prior, prior.key == key, Date().timeIntervalSince(prior.date) <= 0.5 {
                _ = performManual(proxy: proxy)
            }
        }
    }

    private func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            #if LAYOUT_SWITCHER_QA
            qaCount(type == .tapDisabledByTimeout ? "event.tapTimeout" : "event.tapDisabled")
            #endif
            clearContext()
            if let tap, monitoringEnabled, !IsSecureEventInputEnabled() { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == marker { return pass }
        #if LAYOUT_SWITCHER_QA
        let isQAKey = event.getIntegerValueField(.eventSourceUserData) == qaMarker
        if type == .keyDown && isQAKey {
            qaCount("qa.seen")
        }
        // Do not keep typing if a human or another automation starts using
        // the Mac. Leave the external input untouched and stop this fixture.
        if qaRunning && !isQAKey && [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].contains(type) {
            qaRunning = false
            qaCount("qa.aborted.externalInput")
            qaFlush()
        }
        #endif
        cancelDeferred()
        guard monitoringEnabled, !IsSecureEventInputEnabled(),
              let front = NSWorkspace.shared.frontmostApplication, !excluded(front) else {
            clearContext()
            return pass
        }
        #if LAYOUT_SWITCHER_QA
        if type == .keyDown { qaCount("event.keyDown") }
        if type == .leftMouseDown { qaCount("event.mouseDown") }
        #endif
        if front.processIdentifier != previousPID {
            clearContext()
            previousPID = front.processIdentifier
        }
        if type == .flagsChanged {
            handleModifiers(proxy: proxy, event: event)
            return pass
        }
        optionPress = nil
        guard type == .keyDown else { clearContext(); return pass }
        let key = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        // Ctrl-Shift-Space is an explicit manual conversion / reversal gesture.
        if hotkey == .controlShiftSpace, key == CGKeyCode(kVK_Space), flags.contains(.maskControl), flags.contains(.maskShift),
           !flags.contains(.maskCommand), !flags.contains(.maskAlternate) {
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return nil }
            return performManual(proxy: proxy) ? nil : pass
        }
        if flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskAlternate) {
            clearContext()
            return pass
        }
        let space = key == CGKeyCode(kVK_Space)
        let newline = key == CGKeyCode(kVK_Return) || key == CGKeyCode(kVK_ANSI_KeypadEnter)
        let tab = key == CGKeyCode(kVK_Tab)
        if space || newline || tab {
            if let candidate = word, let current = currentLayout(), candidate.from.id == current.id {
                // Return/Tab can submit or move focus; never schedule an edit
                // across them. A literal space is verified after delivery.
                #if LAYOUT_SWITCHER_QA
                if space { qaCount("tracking.space") }
                #endif
                if space, enabled, !candidate.autoLocked, !protectedByRule(candidate, early: false),
                   FieldPolicy.canAutomaticallySwitch(kind: candidate.focus.kind, early: false, onSpace: true),
                   detector.shouldConvert(original: candidate.original, converted: candidate.converted, from: candidate.from.language,
                                          conversational: candidate.focus.kind == .multiline) {
                    queueAutomatic(candidate, trailingSpace: true)
                } else if space, verified(candidate, displayed: candidate.original, trailingSpace: false) {
                    last = LastWord(word: candidate, corrected: false, date: Date())
                } else {
                    last = nil
                }
                word = nil
                if !space { last = nil }
                boundary = !tab
            } else {
                clearContext(allowNext: !tab)
            }
            return pass
        }
        last = nil
        if key == CGKeyCode(kVK_Delete) {
            if var candidate = word, !candidate.original.isEmpty {
                candidate.original.removeLast()
                candidate.converted.removeLast()
                if candidate.original.isEmpty { word = nil; boundary = true }
                else { word = candidate }
            } else { clearContext() }
            return pass
        }
        // Reject repeat, navigation, punctuation, numbers, unknown focus, and unsupported layouts.
        guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
              let current = currentLayout() else {
            clearContext()
            return pass
        }
        if let candidate = word {
            guard candidate.from.id == current.id, stillFocused(candidate.focus, app: front) else { clearContext(); return pass }
            guard let original = current.character(key: key, flags: flags),
                  let converted = candidate.to.character(key: key, flags: flags),
                  isInputCharacter(original, in: current.language),
                  isInputCharacter(converted, in: candidate.to.language),
                  candidate.original.utf16.count < 48 else { clearContext(); return pass }
            var updated = candidate
            updated.original += original
            updated.converted += converted
            if enabled, earlySwitching, !candidate.autoLocked, !protectedByRule(updated, early: true),
               FieldPolicy.canAutomaticallySwitch(kind: candidate.focus.kind, early: true, onSpace: false),
               (candidate.focus.kind == .address
                    ? detector.shouldConvertEarlyInAddress(original: updated.original, converted: updated.converted, from: current.language)
                    : detector.shouldConvertEarly(original: updated.original, converted: updated.converted, from: current.language)) {
                queueAutomatic(updated, trailingSpace: false)
            } else {
                fieldDiagnostic = .lowConfidence
            }
            word = updated
            #if LAYOUT_SWITCHER_QA
            qaCount("tracking.continued")
            #endif
        } else {
            guard let focus = trackingFocus(),
                  (focus.coordinate == .unresolved || startsAtBoundary(focus)),
                  let other = counterpart(to: current),
                  let original = current.character(key: key, flags: flags),
                  let converted = other.character(key: key, flags: flags),
                  isInputCharacter(original, in: current.language),
                  isInputCharacter(converted, in: other.language) else { clearContext(); return pass }
            word = TypedWord(focus: focus, from: current, to: other, original: original, converted: converted)
            #if LAYOUT_SWITCHER_QA
            qaCount("tracking.started")
            #endif
            boundary = false
        }
        return pass
    }

    func manualConvertOrUndo() {
        cancelDeferred()
        _ = performManual(proxy: nil)
    }

    private func performManual(proxy: CGEventTapProxy?) -> Bool {
        guard monitoringEnabled, !IsSecureEventInputEnabled(), CGPreflightPostEventAccess() else { clearContext(); return false }
        func submit(_ candidate: TypedWord, corrected: Bool, trailingSpace: Bool) -> Bool {
            let displayed = corrected ? candidate.original : candidate.converted
            let target = corrected ? candidate.converted : candidate.original
            let layout = corrected ? candidate.to : candidate.from
            guard let anchored = anchored(candidate, displayed: displayed, trailingSpace: trailingSpace),
                  let generation = correctionFence.schedule(), correctionFence.beginWrite(generation) else { return false }
            guard replace(anchored, current: displayed, target: target, layout: layout,
                          trailingSpace: trailingSpace, proxy: proxy), correctionFence.submitted(generation) else {
                correctionFence.finish(generation, confirmed: false)
                return false
            }
            word = nil
            last = nil
            boundary = false
            confirmReplacement(anchored, corrected: corrected, trailingSpace: trailingSpace,
                               automatic: false, generation: generation)
            return true
        }
        if let last, Date().timeIntervalSince(last.date) <= 8 {
            // Never fall through to another edit after an attempted reversal.
            return submit(last.word, corrected: !last.corrected, trailingSpace: true)
        }
        if let candidate = word {
            return submit(candidate, corrected: true, trailingSpace: false)
        }
        clearContext()
        return convertSelectedText()
    }

    /// Explicit hotkey only. Read at most the user's verified selection in an
    /// AXTextArea, never the entire document or clipboard. Do not retain it.
    /// Some apps expose selection but don't allow AXSelectedText to be set; in
    /// those apps we safely decline rather than emulate an unverified paste.
    private func convertSelectedText() -> Bool {
        guard let selected = focusedSelection(), (1...4096).contains(selected.length),
              let from = currentLayout(), let to = counterpart(to: from) else { return false }
        let focus = selected.focus
        guard fields.writable(focus.element, kAXSelectedTextAttribute),
              let source = textInRange(focus, length: selected.length),
              source.utf16.count == selected.length else { return false }

        var map: [Character: Character] = [:]
        // Determine the actual installed keyboard mappings, not a fixed table.
        // Other characters (digits, whitespace, emoji, etc.) remain untouched.
        for code in 0..<128 {
            for flags: CGEventFlags in [[], .maskShift] {
                guard let lhs = from.character(key: CGKeyCode(code), flags: flags),
                      let rhs = to.character(key: CGKeyCode(code), flags: flags),
                      isInputCharacter(lhs, in: from.language), isInputCharacter(rhs, in: to.language),
                      let lc = lhs.first, let rc = rhs.first else { continue }
                map[lc] = rc
            }
        }
        let target = String(source.map { map[$0] ?? $0 })
        guard target != source else { return false }

        func selectionUnchanged() -> Bool {
            guard let now = focusedSelection(), now.focus.sameField(as: focus),
                  now.focus.caret == focus.caret, now.length == selected.length,
                  textInRange(focus, length: selected.length) == source else { return false }
            return !IsSecureEventInputEnabled()
        }
        guard selectionUnchanged(), TISSelectInputSource(to.source) == noErr else { return false }
        guard selectionUnchanged() else {
            _ = TISSelectInputSource(from.source)
            return false
        }
        guard fields.replaceSelection(focus, text: target) else {
            // A timed-out write may have happened. Never send another edit.
            fieldDiagnostic = .editUnconfirmed
            return true
        }
        preferredSources[to.language] = to.id
        if let now = focusedSelection(), now.focus.sameField(as: focus),
           textInRange(focus, length: target.utf16.count) == target {
            fieldDiagnostic = .switched
            notifySwitch(automatic: false)
        } else {
            fieldDiagnostic = .editUnconfirmed
        }
        return true
    }

    private func replace(_ candidate: TypedWord, current: String, target: String, layout: KeyboardLayout,
                         trailingSpace: Bool, proxy: CGEventTapProxy?) -> Bool {
        guard !IsSecureEventInputEnabled(), CGPreflightPostEventAccess(),
              let source = CGEventSource(stateID: .privateState),
              verified(candidate, displayed: current, trailingSpace: trailingSpace) else { return false }
        let count = current.utf16.count + (trailingSpace ? 1 : 0)
        let replacement = target + (trailingSpace ? " " : "")
        // Do not temporarily mutate AXSelectedTextRange: asynchronous browser
        // setters can leave a selection active under the user's next key.
        // AXSelectedText is reserved for an explicitly selected manual edit.
        // Here a fully verified caret/prefix is the prerequisite for one
        // prebuilt physical-key replay. Never replay again after submission.
        source.userData = marker
        var events: [CGEvent] = []
        func addPair(key: CGKeyCode, flags: CGEventFlags = [], text: String? = nil) -> Bool {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return false }
            for event in [down, up] {
                event.flags = flags
                event.setIntegerValueField(.eventSourceUserData, value: marker)
                if let text {
                    let units = Array(text.utf16)
                    units.withUnsafeBufferPointer { buffer in
                        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: buffer.baseAddress)
                    }
                }
                events.append(event)
            }
            return true
        }
        for _ in 0..<count {
            guard addPair(key: CGKeyCode(kVK_Delete)) else { return false }
        }
        for character in replacement {
            guard let (key, flags) = layout.stroke(for: character),
                  addPair(key: key, flags: flags, text: String(character)) else { return false }
        }
        guard verified(candidate, displayed: current, trailingSpace: trailingSpace),
              TISSelectInputSource(layout.source) == noErr else { return false }
        guard fields.stillFocused(candidate.focus), !IsSecureEventInputEnabled(),
              currentLayout()?.id == layout.id else {
            fieldDiagnostic = .sourceUnavailable
            return false
        }
        preferredSources[layout.language] = layout.id
        for event in events {
            if let proxy { event.tapPostEvent(proxy) }
            else { event.post(tap: .cgSessionEventTap) }
        }
        return true
    }
}
