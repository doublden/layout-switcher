import AppKit
import Combine
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// Same native transient popover workflow as the user's Mac Awake utility.
private let panelSize = NSSize(width: 354, height: 370)

enum SwitcherPage: String {
    case main, settings, help, permissions, applications, exceptions

    func title(in language: InterfaceLanguage) -> String {
        switch self {
        case .main: "Layout Switcher"
        case .settings: language.text("Настройки", "Settings")
        case .help: language.text("Справка", "Help")
        case .permissions: language.text("Разрешения", "Permissions")
        case .applications: language.text("Исключённые приложения", "Excluded apps")
        case .exceptions: language.text("Исключения слов", "Word exceptions")
        }
    }
}

// UI preferences contain only user-chosen options and explicitly entered exceptions.
// The keyboard engine's in-memory text is never passed to the UI or stored here.
@MainActor
final class AppController: NSObject, NSApplicationDelegate, ObservableObject {
    private let defaults = UserDefaults.standard
    let engine = KeyboardEngine()

    @Published var interfaceLanguage: InterfaceLanguage {
        didSet {
            defaults.set(interfaceLanguage.rawValue, forKey: "interfaceLanguage")
            // Clear transient error messages previously displayed in the other language.
            loginError = nil
            exclusionError = nil
            ruleError = nil
            permissionLinkError = nil
            updateStatus(engine.status)
        }
    }
    @Published private(set) var easterEggActive = false
    private var easterEggTrigger = EasterEggTrigger()
    private var easterEggTask: Task<Void, Never>?

    func t(_ russian: String, _ english: String) -> String {
        interfaceLanguage.text(russian, english)
    }

    @Published private(set) var status: EngineStatus
    @Published var autoEnabled: Bool {
        didSet {
            guard autoEnabled != oldValue else { return }
            defaults.set(autoEnabled, forKey: "automaticSwitching")
            engine.enabled = autoEnabled
            refreshPermissions()
        }
    }
    @Published var earlySwitching: Bool {
        didSet {
            defaults.set(earlySwitching, forKey: "earlySwitching")
            engine.earlySwitching = earlySwitching
        }
    }
    @Published var hotkey: SwitchHotkey {
        didSet {
            defaults.set(hotkey.rawValue, forKey: "switchHotkey")
            engine.hotkey = hotkey
        }
    }
    @Published var manualWhenPaused: Bool {
        didSet {
            defaults.set(manualWhenPaused, forKey: "manualWhenPaused")
            engine.manualWhenPaused = manualWhenPaused
        }
    }
    @Published var sound: SwitchSound {
        didSet {
            defaults.set(sound.rawValue, forKey: "switchSound")
            if sound != .off { defaults.set(sound.rawValue, forKey: "lastSwitchSound") }
        }
    }
    @Published private(set) var excludedBundleIDs: Set<String>
    @Published private(set) var exceptionRules: [ExceptionRule]
    @Published private(set) var launchAtLogin = false
    @Published private(set) var loginNeedsApproval = false
    @Published private(set) var loginError: String?
    @Published private(set) var exclusionError: String?
    @Published private(set) var ruleError: String?
    @Published private(set) var permissionLinkError: String?
    @Published private(set) var page: SwitcherPage = .main
    @Published var newBundleID = ""
    @Published var newException = ""
    @Published var newExceptionMatch: ExceptionMatch = .exact

    private var pages: [SwitcherPage] = []
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var appPicker: NSOpenPanel?
    private var assistantWindow: NSWindow?
    private var permissionTimer: Timer?
    private var activationObserver: NSObjectProtocol?

    private static let standardExclusions: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.apple.dt.Xcode",
        "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed",
        "com.jetbrains.intellij", "com.jetbrains.pycharm", "com.apple.keychainaccess",
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop"
    ]

    override init() {
        let saved = UserDefaults.standard
        interfaceLanguage = InterfaceLanguage(rawValue: saved.string(forKey: "interfaceLanguage") ?? "") ?? .russian
        autoEnabled = saved.object(forKey: "automaticSwitching") as? Bool ?? true
        earlySwitching = saved.object(forKey: "earlySwitching") as? Bool ?? true
        hotkey = SwitchHotkey(rawValue: saved.string(forKey: "switchHotkey") ?? "") ?? .controlShiftSpace
        manualWhenPaused = saved.object(forKey: "manualWhenPaused") as? Bool ?? false
        sound = SwitchSound.resolved(saved.string(forKey: "switchSound"))
        excludedBundleIDs = Set(saved.stringArray(forKey: "excludedBundleIDs") ?? Array(Self.standardExclusions))
        exceptionRules = saved.data(forKey: "exceptionRules")
            .flatMap { try? JSONDecoder().decode([ExceptionRule].self, from: $0) } ?? []
        status = engine.status
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        engine.onStatus = { [weak self] value in
            DispatchQueue.main.async { [weak self] in self?.updateStatus(value) }
        }
        engine.onSwitch = { [weak self] in
            DispatchQueue.main.async { [weak self] in self?.playSwitchSound() }
        }
        engine.enabled = autoEnabled
        engine.excludedBundleIDs = excludedBundleIDs
        engine.earlySwitching = earlySwitching
        engine.hotkey = hotkey
        engine.manualWhenPaused = manualWhenPaused
        engine.exceptionRules = exceptionRules

        setupPopover()
        configureStatusItem()
        refreshLoginStatus()
        engine.start()
        refreshPermissions()

        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPermissions()
                self?.refreshLoginStatus()
            }
        }
        // The engine also polls. Only refresh from the UI while its popover is open.
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.popover.isShown else { return }
                self.refreshPermissions()
                self.refreshLoginStatus()
            }
        }
        permissionTimer = timer
        RunLoop.main.add(timer, forMode: .common)

        // Never request or modify permissions automatically; first-run onboarding
        // explains which access is required and gives individual system-setting links.
        if !permissionsGranted {
            DispatchQueue.main.async { [weak self] in self?.openPanel(at: .permissions) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openPanel(at: .main)
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        engine.stop()
    }

    private func setupPopover() {
        popover.behavior = .transient
        popover.animates = true
        let host = NSHostingController(rootView: SwitcherPanel(controller: self))
        host.sizingOptions = []
        host.view.frame = NSRect(origin: .zero, size: panelSize)
        popover.contentViewController = host
        popover.contentSize = panelSize
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(statusItemPressed(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item
        updateStatus(engine.status)
    }

    var permissionsGranted: Bool {
        status.accessibility && status.inputMonitoring && status.postingEvents
    }
    var active: Bool {
        autoEnabled && permissionsGranted && status.layoutsReady && status.running && !status.secureInput && status.statisticalModelReady
    }
    var languageTitle: String {
        switch status.language {
        case .russian: "RU"
        case .english: "EN"
        case nil: "—"
        }
    }
    var actionTitle: String { autoEnabled ? t("Выключить", "Turn off") : t("Включить", "Turn on") }

    var titleStatus: String {
        if !autoEnabled { return t("Автопереключение выключено", "Automatic switching is off") }
        if !permissionsGranted { return t("Нужны разрешения", "Permissions needed") }
        if !status.layoutsReady { return t("Нужны раскладки RU и EN", "Russian and English layouts needed") }
        if status.secureInput { return t("Защищённый ввод — пауза", "Secure input — paused") }
        if !status.running { return t("Переключатель не подключён", "Input handler disconnected") }
        if !status.statisticalModelReady { return t("Ограниченное распознавание", "Limited recognition") }
        return t("Автопереключение работает", "Automatic switching is active")
    }
    var statusColor: Color {
        active ? .green : autoEnabled ? .orange : .secondary
    }

    var diagnostic: String {
        var missing: [String] = []
        if !status.accessibility { missing.append(t("универсальный доступ", "accessibility")) }
        if !status.inputMonitoring { missing.append(t("мониторинг ввода", "input monitoring")) }
        if !status.postingEvents { missing.append(t("отправка событий", "event posting")) }
        if !missing.isEmpty {
            return t("Фактический доступ не подтверждён: ", "Access not confirmed: ") + missing.joined(separator: ", ") + t(". Если переключатели macOS уже включены, перезапусти приложение или удали старые записи разрешений и добавь текущую версию заново.", ". If the macOS switches are already on, restart the app or remove its old permission entries and add the current version again.")
        }
        if !autoEnabled {
            return manualWhenPaused ? t("Разрешения подтверждены. Автопереключение выключено, ручная комбинация разрешена.", "Permissions confirmed. Automatic switching is off; the manual shortcut is available.") : t("Разрешения подтверждены. Автопереключение выключено.", "Permissions confirmed. Automatic switching is off.")
        }
        if !status.layoutsReady {
            return t("Добавь русский и английский источники ввода в Системных настройках → Клавиатура → Источники ввода.", "Add Russian and English input sources in System Settings → Keyboard → Input Sources.")
        }
        if status.secureInput {
            return t("macOS защищает текущий ввод. Выйди из защищённого поля и нажми «Проверить».", "macOS is protecting the current input. Leave the secure field and click Check.")
        }
        if !status.running {
            return t("Разрешения подтверждены, но обработчик ввода не подключён. Нажми «Проверить». Если это не поможет, перезапусти приложение.", "Permissions confirmed, but the input handler is disconnected. Click Check. If that does not help, restart the app.")
        }
        if !status.statisticalModelReady {
            return t("Языковая модель не загружена: доступно только ограниченное распознавание целых слов. Переустанови полную сборку.", "The language model did not load: only limited whole-word recognition is available. Reinstall the complete build.")
        }
        return t("Всё в порядке. Разрешения подтверждены, обработчик ввода активен.", "All set. Permissions are confirmed and the input handler is active.")
    }

    var fieldDiagnosticTitle: String {
        switch status.fieldDiagnostic {
        case .uninspected: return t("Поле ещё не проверено", "No field checked yet")
        case .ready: return t("Поле и позиция курсора доступны", "Field and caret are available")
        case .protected: return t("Защищённое поле — пропуск", "Protected field — skipped")
        case .unsupportedRole: return t("Тип поля пока не поддерживается", "Field type not supported yet")
        case .notEditable: return t("Редактируемость поля не подтверждена", "Field editability not confirmed")
        case .noFocus: return t("Нет доступного поля ввода", "No accessible input field")
        case .missingSelection: return t("Приложение не сообщает позицию курсора", "App does not expose the caret")
        case .multipleSelections: return t("Несколько выделений — пропуск", "Multiple selections — skipped")
        case .rangeUnavailable: return t("Не удалось проверить набранный фрагмент", "Typed range could not be verified")
        case .caretMismatch: return t("Позиция курсора изменилась", "Caret position changed")
        case .lowConfidence: return t("Недостаточно уверенное распознавание", "Recognition confidence too low")
        case .editUnconfirmed: return t("Результат замены не подтверждён; повтор не выполняется", "Edit result not confirmed; no retry")
        case .switched: return t("Переключение подтверждено", "Switch confirmed")
        case .sourceUnavailable: return t("Не удалось выбрать раскладку", "Could not select input source")
        }
    }

    private func updateStatus(_ value: EngineStatus) {
        if status != value { status = value }
        guard let button = statusItem?.button else { return }
        let name = active ? "arrow.left.arrow.right" : (autoEnabled ? "exclamationmark.triangle" : "pause.fill")
        let symbol = NSImage(systemSymbolName: name, accessibilityDescription: titleStatus)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        symbol?.isTemplate = true
        button.image = symbol
        button.imagePosition = .imageLeft
        button.title = " " + languageTitle
        button.toolTip = "Layout Switcher — " + titleStatus
        button.setAccessibilityLabel(button.toolTip ?? "Layout Switcher")
    }

    @objc private func statusItemPressed(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if let event, event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            resetEasterEgg()
            popover.performClose(nil)
            NSMenu.popUpContextMenu(quickMenu(), with: event, for: sender)
        } else if popover.isShown {
            resetEasterEgg()
            popover.performClose(nil)
        } else {
            openPanel(at: .main)
        }
    }

    private func quickMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let toggle = NSMenuItem(title: actionTitle, action: autoEnabled ? #selector(turnOff) : #selector(turnOn), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)
        let soundItem = NSMenuItem(title: sound == .off ? t("Включить звук", "Turn sound on") : t("Выключить звук", "Turn sound off"),
                                   action: #selector(toggleSound), keyEquivalent: "")
        soundItem.target = self
        menu.addItem(soundItem)
        let settings = NSMenuItem(title: t("Настройки…", "Settings…"), action: #selector(openSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: t("Закрыть Layout Switcher", "Quit Layout Switcher"), action: #selector(quitApplication), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        return menu
    }

    @objc private func turnOn() {
        guard !autoEnabled else { return }
        autoEnabled = true
        if !permissionsGranted { openPanel(at: .permissions) }
    }
    @objc private func turnOff() { autoEnabled = false }
    @objc private func openSettings() { openPanel(at: .settings) }

    func toggleAuto() {
        if autoEnabled { turnOff() } else { turnOn() }
    }

    func toggleFromMainButton() {
        guard !easterEggActive else { return }
        if easterEggTrigger.tap(at: ProcessInfo.processInfo.systemUptime) {
            // Ten ordinary toggles have their normal effect; the prank is visual only.
            toggleAuto()
            guard page == .main else { return }
            easterEggActive = true
            easterEggTask?.cancel()
            easterEggTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                self?.easterEggActive = false
            }
        } else {
            toggleAuto()
        }
    }

    private func resetEasterEgg() {
        easterEggTrigger.reset()
        easterEggTask?.cancel()
        easterEggActive = false
    }

    @objc private func toggleSound() {
        if sound == .off {
            let last = SwitchSound.resolved(defaults.string(forKey: "lastSwitchSound"))
            sound = last == .off ? SwitchSound.resolved(nil) : last
        } else {
            sound = .off
        }
    }

    func playSwitchSound() { if sound != .off { SwitchSound.play(sound) } }
    func previewSound() { playSwitchSound() }

    private func openPanel(at destination: SwitcherPage) {
        guard let button = statusItem?.button else { return }
        resetEasterEgg()
        pages = destination == .main ? [] : [.main]
        page = destination
        refreshPermissions()
        refreshLoginStatus()
        if popover.isShown { return }
        popover.contentSize = panelSize
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    func goTo(_ destination: SwitcherPage) {
        guard destination != page else { return }
        resetEasterEgg()
        pages.append(page)
        page = destination
        if destination == .permissions { refreshPermissions() }
    }

    func goBack() { resetEasterEgg(); page = pages.popLast() ?? .main }

    @objc func quitApplication() { NSApp.terminate(nil) }

    func refreshPermissions() {
        engine.refreshPermissions(request: false)
        updateStatus(engine.status)
    }

    func showPermissionAssistant() {
        resetEasterEgg()
        if let existing = assistantWindow, existing.isVisible {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 532, height: 484),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = PermissionAssistant.title(in: interfaceLanguage)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 430, height: 360)
        window.contentView = NSHostingView(rootView: PermissionAssistantView(language: interfaceLanguage, copyState: PermissionAssistantCopyState()))
        assistantWindow = window
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func openAccessibilitySettings() { openPrivacySettings("Privacy_Accessibility") }
    func openInputMonitoringSettings() { openPrivacySettings("Privacy_ListenEvent") }

    private func openPrivacySettings(_ anchor: String) {
        permissionLinkError = nil
        // The URL opens the individual permission page; the page also names the
        // full navigation path in case a future macOS release ignores deep links.
        let links = [
            "x-apple.systempreferences:com.apple.preference.security?\(anchor)",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)"
        ]
        for link in links {
            if let url = URL(string: link), NSWorkspace.shared.open(url) { return }
        }
        permissionLinkError = t("Прямая ссылка недоступна. Открыты общие настройки; воспользуйся указанным путём.", "The direct link is unavailable. General settings opened; follow the indicated path.")
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security"),
           NSWorkspace.shared.open(url) { return }
        let opened = NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
        if !opened {
            permissionLinkError = t("Не удалось открыть настройки автоматически. Открой Системные настройки вручную.", "Could not open settings automatically. Open System Settings manually.")
        }
    }

    func refreshLoginStatus() {
        let state = SMAppService.mainApp.status
        launchAtLogin = state == .enabled || state == .requiresApproval
        loginNeedsApproval = state == .requiresApproval
    }

    func setLaunchAtLogin(_ value: Bool) {
        loginError = nil
        do {
            let service = SMAppService.mainApp
            if value {
                if service.status != .enabled && service.status != .requiresApproval { try service.register() }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
        } catch {
            loginError = t("Не удалось изменить автозапуск: ", "Could not change launch at login: ") + error.localizedDescription
        }
        refreshLoginStatus()
    }

    func addExcludedBundleID(_ input: String) {
        exclusionError = nil
        let id = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.contains("."), id.count <= 255,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }) else {
            exclusionError = t("Укажи идентификатор приложения, например com.apple.Terminal.", "Enter an app identifier, for example com.apple.Terminal.")
            return
        }
        var entries = excludedBundleIDs
        entries.insert(id)
        setExclusions(entries)
    }

    func addBundleID() {
        addExcludedBundleID(newBundleID)
        if exclusionError == nil { newBundleID = "" }
    }

    func chooseExcludedApp() {
        exclusionError = nil
        let picker = NSOpenPanel()
        picker.title = t("Выбрать приложение", "Choose application")
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.treatsFilePackagesAsDirectories = false
        picker.allowsMultipleSelection = false
        picker.allowedContentTypes = [.applicationBundle]
        // The temporary picker owns its window; no sheet on a transient popover.
        appPicker = picker
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        picker.begin { [weak self, weak picker] response in
            guard let self else { return }
            if response == .OK, let url = picker?.url {
                if let identifier = Bundle(url: url)?.bundleIdentifier {
                    self.addExcludedBundleID(identifier)
                } else {
                    self.exclusionError = t("У выбранного приложения не найден идентификатор.", "The selected app has no bundle identifier.")
                }
            }
            self.appPicker = nil
            self.openPanel(at: .applications)
            self.pages = [.main, .settings]
        }
    }

    func removeExcludedBundleID(_ id: String) {
        var entries = excludedBundleIDs
        entries.remove(id)
        setExclusions(entries)
    }

    private func setExclusions(_ entries: Set<String>) {
        excludedBundleIDs = entries
        defaults.set(entries.sorted(), forKey: "excludedBundleIDs")
        engine.excludedBundleIDs = entries
    }

    func appName(_ id: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return FileManager.default.displayName(atPath: url.path)
                .replacingOccurrences(of: ".app", with: "")
        }
        return id
    }

    func addException() {
        ruleError = nil
        let value = newException.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 64,
              !value.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
              }) else {
            ruleError = t("Введи слово или часть слова без пробелов (до 64 символов).", "Enter a word or part of a word without spaces (up to 64 characters).")
            return
        }
        guard !exceptionRules.contains(where: {
            $0.match == newExceptionMatch && $0.text.caseInsensitiveCompare(value) == .orderedSame
        }) else {
            ruleError = t("Такое исключение уже добавлено.", "This exception already exists.")
            return
        }
        setExceptionRules(exceptionRules + [ExceptionRule(text: value, match: newExceptionMatch)])
        newException = ""
    }

    func removeException(_ id: UUID) {
        setExceptionRules(exceptionRules.filter { $0.id != id })
    }

    private func setExceptionRules(_ rules: [ExceptionRule]) {
        exceptionRules = rules
        if let bytes = try? JSONEncoder().encode(rules) {
            defaults.set(bytes, forKey: "exceptionRules")
        }
        engine.exceptionRules = rules
    }
}

private extension SwitchHotkey {
    var title: String {
        switch self {
        case .controlShiftSpace: "Ctrl + Shift + Space"
        case .optionTap: "Alt (Option)"
        }
    }
}

private extension ExceptionMatch {
    func title(in language: InterfaceLanguage) -> String {
        switch self {
        case .exact: language.text("Совпадает", "Matches exactly")
        case .prefix: language.text("Начинается с", "Starts with")
        case .contains: language.text("Содержит", "Contains")
        }
    }
}

private struct SwitcherPanel: View {
    @ObservedObject var controller: AppController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    private func t(_ russian: String, _ english: String) -> String { controller.t(russian, english) }
    private var haunted: Bool { controller.easterEggActive && controller.page == .main }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            ScrollView(.vertical, showsIndicators: true) {
                pageContent
                    .padding(.bottom, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(controller.page)
            }
            if controller.page == .permissions {
                Divider()
                Button(action: controller.refreshPermissions) {
                    Text(t("Проверить", "Check"))
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent)
                Button(action: controller.showPermissionAssistant) {
                    Label(PermissionAssistant.title(in: controller.interfaceLanguage), systemImage: "sparkles")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .frame(width: panelSize.width, height: panelSize.height)
        .rotationEffect(.degrees(haunted && !reduceMotion ? -1.7 : 0))
        .scaleEffect(x: haunted && !reduceMotion ? 0.96 : 1, y: haunted && !reduceMotion ? 0.98 : 1)
        .environment(\.colorScheme, haunted ? .dark : colorScheme)
        .background {
            if haunted {
                ZStack {
                    LinearGradient(colors: [Color(red: 0.19, green: 0.01, blue: 0.02), Color(red: 0.42, green: 0.018, blue: 0.03)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    EasterEggRain().opacity(0.32)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .overlay {
            if haunted {
                EasterEggRain()
                    .opacity(0.19)
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: haunted)
        .clipped()
    }

    private var header: some View {
        HStack(spacing: 4) {
            if controller.page != .main {
                headerIcon("chevron.left", label: t("Назад", "Back"), action: controller.goBack)
            }
            Text(controller.page.title(in: controller.interfaceLanguage))
                .font(.system(size: 14, weight: .semibold))
            Spacer()
            if controller.page == .main {
                headerIcon("questionmark.circle", label: t("Справка", "Help")) { controller.goTo(.help) }
                headerIcon("ellipsis", label: t("Настройки", "Settings")) { controller.goTo(.settings) }
            }
        }
    }

    private func headerIcon(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 40, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var pageContent: some View {
        switch controller.page {
        case .main: main
        case .settings: settings
        case .help: help
        case .permissions: permissions
        case .applications: applications
        case .exceptions: exceptions
        }
    }

    private var main: some View {
        VStack(spacing: 13) {
            ZStack(alignment: .bottomTrailing) {
                Circle()
                    .fill(controller.statusColor.opacity(0.12))
                    .frame(width: 70, height: 70)
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(controller.statusColor)
                    .frame(width: 70, height: 70)
                Circle()
                    .fill(controller.statusColor)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                    .offset(x: -4, y: -4)
            }
            .accessibilityHidden(true)
            Group {
                if controller.autoEnabled && !controller.permissionsGranted {
                    Button { controller.goTo(.permissions) } label: {
                        Text(controller.titleStatus)
                            .underline()
                            .foregroundStyle(Color.accentColor)
                            .frame(maxWidth: .infinity, minHeight: 45)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(t("Открыть раздел разрешений", "Open Permissions"))
                    .accessibilityHint(t("Открывает раздел разрешений", "Opens the Permissions page"))
                } else {
                    Text(controller.titleStatus).frame(height: 45)
                }
            }
            .font(.system(size: 18, weight: .semibold))
            .multilineTextAlignment(.center)
            HStack(spacing: 6) {
                Text(t("Текущая раскладка", "Current layout"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(controller.languageTitle)
                    .font(.system(.callout, design: .monospaced, weight: .semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: Capsule())
            }
            Group {
                if controller.active {
                    Text(controller.earlySwitching ? t("Переключает во время набора.", "Switches as you type.") : t("Переключает в конце слова.", "Switches at the end of a word."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if controller.autoEnabled {
                    Button {
                        controller.goTo(.permissions)
                    } label: {
                        Label(t("Проверить состояние", "Check status"), systemImage: "exclamationmark.circle")
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                } else {
                    Color.clear.accessibilityHidden(true)
                }
            }
            .frame(height: 18)
            Button(action: controller.toggleFromMainButton) {
                Text(haunted ? t("НЕ БАЛУЙТЕСЬ!", "DON’T PLAY WITH IT!") : controller.actionTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 43)
            }
            .buttonStyle(GlassActionStyle(enabled: controller.autoEnabled, haunted: haunted))
            .shadow(color: haunted ? Color.red.opacity(0.85) : .clear, radius: 12)
            .allowsHitTesting(!haunted)
            if !controller.permissionsGranted && !controller.autoEnabled {
                Button(t("Настроить разрешения", "Configure permissions")) { controller.goTo(.permissions) }.buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 7)
        .padding(.bottom, 5)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 11) {
            Picker(t("Язык интерфейса", "Language"), selection: $controller.interfaceLanguage) {
                ForEach(InterfaceLanguage.allCases) { language in Text(language.title).tag(language) }
            }
            Divider()
            Text(t("Автопереключение", "Automatic switching")).font(.subheadline.weight(.semibold))
            Picker(t("Когда переключать", "When to switch"), selection: $controller.earlySwitching) {
                Text(t("Во время набора", "As you type")).tag(true)
                Text(t("В конце слова", "At word end")).tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Divider()
            Text(t("Ручная комбинация", "Manual shortcut")).font(.subheadline.weight(.semibold))
            Picker(t("Горячая клавиша", "Shortcut"), selection: $controller.hotkey) {
                ForEach(SwitchHotkey.allCases, id: \.rawValue) { key in Text(key.title).tag(key) }
            }
            .labelsHidden()
            if controller.hotkey == .optionTap {
                Text(t("Короткое одиночное нажатие Alt (Option).", "A brief single press of Alt (Option)."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle(t("Работает при выключенной автоматике", "Allow manual switching when paused"), isOn: $controller.manualWhenPaused)
                .toggleStyle(.checkbox)
                .font(.callout)
            Divider()
            Text(t("Звук переключения", "Switching sound")).font(.subheadline.weight(.semibold))
            HStack {
                Picker(t("Звук", "Sound"), selection: $controller.sound) {
                    ForEach(SwitchSound.availableCases, id: \.rawValue) { sound in Text(sound.title(in: controller.interfaceLanguage)).tag(sound) }
                }
                .labelsHidden()
                Button(action: controller.previewSound) {
                    Image(systemName: "speaker.wave.2")
                }
                .help(t("Прослушать звук", "Preview sound"))
                .accessibilityLabel(t("Прослушать звук", "Preview sound"))
                .disabled(controller.sound == .off)
            }
            Divider()
            Toggle(t("Запуск при входе в систему", "Launch at login"), isOn: Binding(
                get: { controller.launchAtLogin },
                set: { controller.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.checkbox)
            if controller.loginNeedsApproval {
                Button(t("Разрешить автозапуск в настройках", "Allow launch at login in Settings")) { SMAppService.openSystemSettingsLoginItems() }
                    .buttonStyle(.link).font(.caption)
            }
            if let error = controller.loginError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
            Divider()
            navigationRow(t("Исключённые приложения", "Excluded apps"), symbol: "macwindow", count: controller.excludedBundleIDs.count, destination: .applications)
            navigationRow(t("Исключения слов", "Word exceptions"), symbol: "textformat", count: controller.exceptionRules.count, destination: .exceptions)
            navigationRow(t("Разрешения", "Permissions"), symbol: "lock.shield", destination: .permissions)
            Divider()
            Button(t("Закрыть Layout Switcher", "Quit Layout Switcher"), action: controller.quitApplication)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func navigationRow(_ title: String, symbol: String, count: Int? = nil, destination: SwitcherPage) -> some View {
        Button {
            controller.goTo(destination)
        } label: {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                if let count { Text("\(count)").monospacedDigit().foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(t("Доступ проверяется напрямую в macOS.", "Access is checked directly with macOS."))
                .font(.caption)
                .foregroundStyle(.secondary)
            permissionButton(
                title: t("Универсальный доступ", "Accessibility"),
                granted: controller.status.accessibility && controller.status.postingEvents,
                action: controller.openAccessibilitySettings
            )
            Text(t("Конфиденциальность и безопасность → Универсальный доступ (macOS 27: «Управление устройством и доступ к данным»).", "Privacy & Security → Accessibility (may appear as Device Management and Data Access in macOS 27)."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            resultLine(t("Доступ к интерфейсу (AX)", "Accessibility (AX)"), valid: controller.status.accessibility)
            resultLine(t("Отправка событий", "Event posting"), valid: controller.status.postingEvents)
            Divider()
            permissionButton(title: t("Мониторинг ввода", "Input Monitoring"), granted: controller.status.inputMonitoring, action: controller.openInputMonitoringSettings)
            Text(t("Конфиденциальность и безопасность → Мониторинг ввода.", "Privacy & Security → Input Monitoring."))
                .font(.caption)
                .foregroundStyle(.secondary)
            resultLine(t("Прослушивание событий", "Event listening"), valid: controller.status.inputMonitoring)
            Divider()
            resultLine(t("Раскладки RU и EN", "Russian and English layouts"), valid: controller.status.layoutsReady)
            resultLine(t("Обработчик ввода", "Input handler"), valid: controller.status.running)
            resultLine(t("Языковая модель", "Language model"), valid: controller.status.statisticalModelReady)
            Text(controller.diagnostic)
                .foregroundStyle(controller.active ? Color.green : .secondary)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Text(t("Последняя проверка поля", "Last field check")).font(.caption.weight(.semibold))
            Text(controller.fieldDiagnosticTitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = controller.permissionLinkError {
                Text(error).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    private func permissionButton(title: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 7) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? Color.green : .orange)
                .accessibilityLabel(granted ? t("Разрешено", "Allowed") : t("Требуется доступ", "Access needed"))
            Text(title).font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(t("Открыть", "Open"), action: action)
                .buttonStyle(.bordered)
                .accessibilityLabel(t("Открыть настройки: ", "Open settings: ") + title)
        }
    }

    private func resultLine(_ title: String, valid: Bool) -> some View {
        HStack {
            Text(title).font(.caption)
            Spacer()
            Text(valid ? t("Подтверждено", "Confirmed") : t("Не подтверждено", "Not confirmed"))
                .font(.caption)
                .foregroundStyle(valid ? Color.green : .secondary)
        }
    }

    private var applications: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(t("Автоматическая конвертация не выполняется в этих приложениях. Защищённые поля и системные исключения пропускаются независимо от списка.", "Automatic conversion is skipped in these apps. Secure fields and system exclusions are always skipped."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(t("Добавить приложение…", "Add application…"), systemImage: "plus", action: controller.chooseExcludedApp)
                .buttonStyle(.bordered)
            HStack {
                TextField("Bundle ID", text: $controller.newBundleID)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(controller.addBundleID)
                Button(t("Добавить", "Add"), action: controller.addBundleID)
                    .disabled(controller.newBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let error = controller.exclusionError { Text(error).font(.caption).foregroundStyle(.orange) }
            Divider()
            if controller.excludedBundleIDs.isEmpty {
                Text(t("Нет пользовательских исключений", "No custom exclusions")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(controller.excludedBundleIDs.sorted(), id: \.self) { id in
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(controller.appName(id)).font(.callout).lineLimit(1)
                        if controller.appName(id) != id {
                            Text(id).foregroundStyle(.secondary).font(.caption2).lineLimit(1)
                        }
                    }
                    Spacer()
                    Button {
                        controller.removeExcludedBundleID(id)
                    } label: {
                        Image(systemName: "minus.circle").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t("Удалить исключение ", "Remove exclusion ") + id)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var exceptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(t("Проверяются набранное слово и его вариант в другой раскладке, без учёта регистра. Исключение «Содержит» действует с момента совпадения. Чтобы учитывать ещё не набранную часть слова, выбери режим в конце слова.", "The typed word and its other-layout equivalent are checked without regard to case. Contains rules apply once matched. Choose end-of-word mode to check the remaining letters."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker(t("Тип совпадения", "Match type"), selection: $controller.newExceptionMatch) {
                ForEach(ExceptionMatch.allCases, id: \.rawValue) { type in Text(type.title(in: controller.interfaceLanguage)).tag(type) }
            }
            HStack {
                TextField(t("Слово или часть слова", "Word or part of a word"), text: $controller.newException)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(controller.addException)
                Button(t("Добавить", "Add"), action: controller.addException)
                    .disabled(controller.newException.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let error = controller.ruleError { Text(error).font(.caption).foregroundStyle(.orange) }
            Divider()
            if controller.exceptionRules.isEmpty {
                Text(t("Нет исключений слов", "No word exceptions")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(controller.exceptionRules) { rule in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rule.text).font(.callout)
                        Text(rule.match.title(in: controller.interfaceLanguage)).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        controller.removeException(rule.id)
                    } label: {
                        Image(systemName: "minus.circle").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t("Удалить правило ", "Remove rule ") + rule.text)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("Layout Switcher распознаёт текст, набранный в неправильной русской или английской раскладке, и переключает её. Например, ghbdtn → привет.", "Layout Switcher detects typing in the wrong Russian or English layout and switches it. For example, ghbdtn → привет."))
            Text(t("Включи автоматическое переключение и выдай необходимые разрешения macOS. Если исправление не требуется, используй ручную комбинацию для отмены последнего переключения.", "Turn on automatic switching and grant the required macOS permissions. If a correction is unwanted, use the manual shortcut to undo the last switch."))
            Text(t("Ручная комбинация: \(controller.hotkey.title). Она меняет раскладку последнего слова или выделенного текста в поддерживаемых полях. В настройках можно изменить клавишу и разрешить ручной режим при выключенной автоматике.", "Manual shortcut: \(controller.hotkey.title). It switches the last word or selected text in supported fields. Change the shortcut in Settings, and optionally allow manual switching when paused."))
            Text(t("Не исправляет опечатки по смыслу, не переводит и не сохраняет историю ввода. Пароли, защищённый ввод и неподдерживаемые поля пропускаются.", "It does not correct spelling, translate, or retain typing history. Passwords, secure input, and unsupported fields are skipped."))
            Text(t("Чтобы быстро включить или выключить утилиту, звук или завершить работу, нажми на значок правой кнопкой мыши либо Control + клик.", "Right-click or Control-click the menu bar icon to quickly toggle switching or sound, or quit the app."))
            Button(t("Настроить разрешения", "Configure permissions")) { controller.goTo(.permissions) }.buttonStyle(.link)
            Divider()
            Text("Layout Switcher " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3.1") + ((Bundle.main.object(forInfoDictionaryKey: "LayoutSwitcherBuildChannel") as? String).flatMap { $0 == "release" ? nil : " (" + $0 + ")" } ?? ""))
                .font(.caption)
                .foregroundStyle(.secondary)
            Link(destination: PermissionAssistant.github) {
                Label("GitHub · doublden", systemImage: "arrow.up.right.square")
            }
            .font(.callout)
            Text(PermissionAssistant.copyright).font(.caption).foregroundStyle(.secondary)
            Text(t("Программа бесплатна и свободна к распространению по лицензиям проекта.", "Free software — redistribution is permitted under the project's licenses."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
    }
}

private final class PermissionAssistantCopyState: ObservableObject {
    @Published var copied = false
    @Published var copyFailed = false
}

private struct PermissionAssistantView: View {
    let language: InterfaceLanguage
    @ObservedObject var copyState: PermissionAssistantCopyState
    private var prompt: String { PermissionAssistant.prompt(in: language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(PermissionAssistant.title(in: language))
                .font(.title2.weight(.semibold))
            Text(PermissionAssistant.instructions(in: language))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(prompt)
                    .font(.system(size: 13))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
            HStack {
                if copyState.copyFailed {
                    Text(language.text("Не удалось скопировать", "Could not copy")).foregroundStyle(.orange).font(.caption)
                } else if copyState.copied {
                    Label(language.text("Скопировано", "Copied"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green).font(.caption)
                }
                Spacer()
                Button {
                    // Only copy the static instructions on explicit user action. Never read clipboard contents.
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    copyState.copied = pasteboard.setString(prompt, forType: .string)
                    copyState.copyFailed = !copyState.copied
                } label: {
                    Label(language.text("Копировать", "Copy"), systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(minWidth: 430, minHeight: 360)
    }
}

@main @MainActor
struct LayoutSwitcherMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppController()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
