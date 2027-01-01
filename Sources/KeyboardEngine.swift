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
}

private struct TextFocus {
    let pid: pid_t
    let element: AXUIElement
    let caret: CFIndex

    func sameField(as other: TextFocus) -> Bool {
        pid == other.pid && CFEqual(element, other.element)
    }
}

private struct TypedWord {
    let focus: TextFocus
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
            pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                self?.updateService()
            }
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
                                language: layout?.language, message: message)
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

    private func clearContext(allowNext: Bool = false) {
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

    private func axAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func focusedSelection() -> (focus: TextFocus, length: CFIndex)? {
        // Do not query text, or even decode a key, while secure input is active.
        guard !IsSecureEventInputEnabled(),
              let app = NSWorkspace.shared.frontmostApplication, !excluded(app) else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXUIElementSetMessagingTimeout(root, 0.09)
        guard let raw = axAttribute(root, kAXFocusedUIElementAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeBitCast(raw, to: AXUIElement.self)
        _ = AXUIElementSetMessagingTimeout(element, 0.09)
        // Initial beta intentionally avoids single-line inputs (passwords, addresses, login forms).
        guard axAttribute(element, kAXRoleAttribute) as? String == kAXTextAreaRole,
              axAttribute(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              let rawRange = axAttribute(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(rawRange) == AXValueGetTypeID() else { return nil }
        let range = unsafeBitCast(rawRange, to: AXValue.self)
        var selected = CFRange()
        guard AXValueGetValue(range, .cfRange, &selected), selected.length >= 0, selected.location >= 0 else { return nil }
        return (TextFocus(pid: app.processIdentifier, element: element, caret: selected.location), selected.length)
    }

    private func focusedText() -> TextFocus? {
        guard let selection = focusedSelection(), selection.length == 0 else { return nil }
        return selection.focus
    }

    private func stillFocused(_ focus: TextFocus, app: NSRunningApplication) -> Bool {
        // Before decoding another pending key, ensure that an in-app focus
        // change did not move it into a different (possibly protected) field.
        // Unlike verified(), this check reads no text or selected range.
        guard !IsSecureEventInputEnabled(), app.processIdentifier == focus.pid else { return false }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXUIElementSetMessagingTimeout(root, 0.05)
        guard let raw = axAttribute(root, kAXFocusedUIElementAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return false }
        let element = unsafeBitCast(raw, to: AXUIElement.self)
        return CFEqual(element, focus.element)
    }

    private func textInRange(_ focus: TextFocus, length: Int) -> String? {
        guard !IsSecureEventInputEnabled(), length >= 0 else { return nil }
        var range = CFRange(location: focus.caret, length: length)
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(focus.element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         parameter, &value) == .success else { return nil }
        return value as? String
    }

    private func startsAtBoundary(_ focus: TextFocus) -> Bool {
        guard focus.caret > 0 else { return focus.caret == 0 }
        if boundary { return true }
        // A click may place the caret at an existing word boundary without a
        // preceding key event. Inspect only a single previous UTF-16 unit in
        // this already verified safe field and never retain the result.
        let prior = TextFocus(pid: focus.pid, element: focus.element, caret: focus.caret - 1)
        guard let previous = textInRange(prior, length: 1), !previous.isEmpty else { return false }
        return previous.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    private func verified(_ candidate: TypedWord, displayed: String, trailingSpace: Bool) -> Bool {
        guard let focus = focusedText(), focus.sameField(as: candidate.focus),
              focus.caret == candidate.focus.caret + displayed.utf16.count + (trailingSpace ? 1 : 0) else { return false }
        // Verify only the narrow range just typed. Never read a whole field or document.
        let expected = displayed + (trailingSpace ? " " : "")
        guard textInRange(candidate.focus, length: expected.utf16.count) == expected else { return false }
        return !IsSecureEventInputEnabled()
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
            clearContext()
            if let tap, monitoringEnabled, !IsSecureEventInputEnabled() { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == marker { return pass }
        guard monitoringEnabled, !IsSecureEventInputEnabled(),
              let front = NSWorkspace.shared.frontmostApplication, !excluded(front) else {
            clearContext()
            return pass
        }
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
                if enabled, !candidate.autoLocked, !protectedByRule(candidate, early: false),
                   detector.shouldConvert(original: candidate.original, converted: candidate.converted, from: candidate.from.language),
                   replace(candidate, current: candidate.original, target: candidate.converted,
                           layout: candidate.to, trailingSpace: false, proxy: proxy) {
                    if space { last = LastWord(word: candidate, corrected: true, date: Date()) }
                    notifySwitch(automatic: true)
                } else if space, verified(candidate, displayed: candidate.original, trailingSpace: false) {
                    last = LastWord(word: candidate, corrected: false, date: Date())
                } else {
                    last = nil
                }
                word = nil
                // Enter/Tab may send a message or move focus rather than insert
                // an undoable delimiter. Only an ordinary space creates a
                // remembered completed word; every later reversal re-verifies it.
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
               detector.shouldConvertEarly(original: updated.original, converted: updated.converted, from: current.language),
               replace(candidate, current: candidate.original, target: updated.converted,
                       layout: candidate.to, trailingSpace: false, proxy: proxy) {
                // candidate.original is ALREADY in the text field, while the
                // newest key is still being processed by this tap. Replace
                // only that verified prefix, append the desired new character
                // and consume the original keydown. Passing it would duplicate
                // the last letter (possibly in the old layout).
                word = TypedWord(focus: candidate.focus, from: candidate.to, to: candidate.from,
                                 original: updated.converted, converted: updated.original, autoLocked: true)
                notifySwitch(automatic: true)
                return nil
            }
            word = updated
        } else {
            guard let focus = focusedText(),
                  startsAtBoundary(focus),
                  let other = counterpart(to: current),
                  let original = current.character(key: key, flags: flags),
                  let converted = other.character(key: key, flags: flags),
                  isInputCharacter(original, in: current.language),
                  isInputCharacter(converted, in: other.language) else { clearContext(); return pass }
            word = TypedWord(focus: focus, from: current, to: other, original: original, converted: converted)
            boundary = false
        }
        return pass
    }

    func manualConvertOrUndo() {
        _ = performManual(proxy: nil)
    }

    private func performManual(proxy: CGEventTapProxy?) -> Bool {
        guard monitoringEnabled, !IsSecureEventInputEnabled(), CGPreflightPostEventAccess() else { clearContext(); return false }
        if let last, Date().timeIntervalSince(last.date) <= 8 {
            let candidate = last.word
            let displayed = last.corrected ? candidate.converted : candidate.original
            let target = last.corrected ? candidate.original : candidate.converted
            let layout = last.corrected ? candidate.from : candidate.to
            if replace(candidate, current: displayed, target: target, layout: layout,
                       trailingSpace: true, proxy: proxy) {
                self.last = LastWord(word: candidate, corrected: !last.corrected, date: Date())
                word = nil
                boundary = true
                notifySwitch(automatic: false)
                return true
            }
        }
        if let candidate = word,
           replace(candidate, current: candidate.original, target: candidate.converted,
                   layout: candidate.to, trailingSpace: false, proxy: proxy) {
            // Allow a second manual toggle when the converted word has not yet been followed by a space.
            word = TypedWord(focus: candidate.focus, from: candidate.to, to: candidate.from,
                             original: candidate.converted, converted: candidate.original, autoLocked: true)
            notifySwitch(automatic: false)
            return true
        }
        clearContext()
        if convertSelectedText() {
            notifySwitch(automatic: false)
            return true
        }
        return false
    }

    /// Explicit hotkey only. Read at most the user's verified selection in an
    /// AXTextArea, never the entire document or clipboard. Do not retain it.
    /// Some apps expose selection but don't allow AXSelectedText to be set; in
    /// those apps we safely decline rather than emulate an unverified paste.
    private func convertSelectedText() -> Bool {
        guard let selected = focusedSelection(), (1...4096).contains(selected.length),
              let from = currentLayout(), let to = counterpart(to: from) else { return false }
        let focus = selected.focus
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(focus.element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue,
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
        guard selectionUnchanged(),
              AXUIElementSetAttributeValue(focus.element, kAXSelectedTextAttribute as CFString, target as CFString) == .success else {
            // No successful text write: attempt to restore previous source.
            _ = TISSelectInputSource(from.source)
            return false
        }
        preferredSources[to.language] = to.id
        // If the same field still contains exactly the replacement at the
        // original range, keep that selection for a quick explicit reversal.
        if let now = focusedSelection(), now.focus.sameField(as: focus),
           textInRange(focus, length: target.utf16.count) == target {
            var range = CFRange(location: focus.caret, length: target.utf16.count)
            if let value = AXValueCreate(.cfRange, &range) {
                _ = AXUIElementSetAttributeValue(focus.element, kAXSelectedTextRangeAttribute as CFString, value)
            }
        }
        return true
    }

    private func replace(_ candidate: TypedWord, current: String, target: String, layout: KeyboardLayout,
                         trailingSpace: Bool, proxy: CGEventTapProxy?) -> Bool {
        guard !IsSecureEventInputEnabled(), CGPreflightPostEventAccess(),
              let source = CGEventSource(stateID: .privateState) else { return false }
        source.userData = marker
        var events: [CGEvent] = []
        func addPair(key: CGKeyCode, text: String? = nil) -> Bool {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return false }
            for event in [down, up] {
                event.flags = []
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
        for _ in 0..<(current.utf16.count + (trailingSpace ? 1 : 0)) {
            guard addPair(key: CGKeyCode(kVK_Delete)) else { return false }
        }
        for char in target {
            guard addPair(key: CGKeyCode(kVK_ANSI_A), text: String(char)) else { return false }
        }
        if trailingSpace && !addPair(key: CGKeyCode(kVK_Space)) { return false }
        // All events ready before making any change. If source selection fails, leave text untouched.
        guard verified(candidate, displayed: current, trailingSpace: trailingSpace),
              TISSelectInputSource(layout.source) == noErr else { return false }
        preferredSources[layout.language] = layout.id
        for event in events {
            if let proxy { event.tapPostEvent(proxy) }
            else { event.post(tap: .cgSessionEventTap) }
        }
        return true
    }
}
