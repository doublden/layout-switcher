import Foundation

/// UI locale, independent of the system's active keyboard layout.
enum InterfaceLanguage: String, CaseIterable, Identifiable {
    case russian = "ru", english = "en"
    var id: String { rawValue }
    var title: String { self == .russian ? "Русский" : "English" }
    func text(_ russian: String, _ english: String) -> String {
        self == .russian ? russian : english
    }
}

/// Ten consecutive quick taps, with no rolling counter or persistence.
struct EasterEggTrigger {
    static let requiredTaps = 10
    static let window: TimeInterval = 6
    static let maximumGap: TimeInterval = 1.2
    private var first: TimeInterval?
    private var last: TimeInterval?
    private var count = 0

    mutating func reset() { first = nil; last = nil; count = 0 }

    mutating func tap(at time: TimeInterval) -> Bool {
        if let first, let last,
           time < last || time - first > Self.window || time - last > Self.maximumGap {
            reset()
        }
        if first == nil { first = time }
        last = time
        count += 1
        guard count == Self.requiredTaps else { return false }
        reset()
        return true
    }
}

/// Static onboarding text. No typed input, user details or machine paths are embedded.
enum PermissionAssistant {
    static func title(in language: InterfaceLanguage) -> String {
        language.text("Попросить ИИ выдать разрешения", "Ask AI to grant permissions")
    }
    static func instructions(in language: InterfaceLanguage) -> String {
        language.text(
            "Скопируйте промт в ИИ-агента с функцией управления компьютером и разрешите ему управлять этим Mac. Подтверждайте системные запросы самостоятельно. Если управление недоступно, агент подскажет шаги вручную.",
            "Copy the prompt into an AI agent with computer control and allow it to operate this Mac. Confirm system security prompts yourself. If computer control is unavailable, the agent can guide you manually."
        )
    }
    static func prompt(in language: InterfaceLanguage) -> String {
        language.text(
            """
            Помоги настроить Layout Switcher (com.doublden.layout-switcher) на моём Mac. Если у тебя есть управление компьютером, используй его; иначе дай пошаговую инструкцию.

            1. Найди запущенную или установленную Layout Switcher.app и открой её страницу «Разрешения». Проверь, какие доступы не подтверждены.
            2. Попроси моего подтверждения на изменение системных разрешений. Затем открой «Системные настройки → Конфиденциальность и безопасность» и включи только для текущей Layout Switcher.app два доступа: «Универсальный доступ» (в некоторых версиях macOS — «Управление устройством и доступ к данным») и «Мониторинг ввода». Если уже включены, но приложение их не видит, после моего подтверждения удали только устаревшие записи этой утилиты, добавь текущий файл .app и перезапусти её при необходимости.
            3. Пароль, Touch ID и другие системные подтверждения оставь мне. Не отключай защиту macOS, не выдавай другие доступы и не меняй настройки иных приложений. Не читай личный текст или пароли.
            4. Вернись в Layout Switcher, нажми «Проверить» и убедись, что доступ к интерфейсу, отправка и прослушивание событий подтверждены. Если чего-то не хватает, сообщи, что именно. Проверь RU/EN на коротком несекретном примере в пустом локальном документе, если я разрешу тест.
            """,
            """
            Help me set up Layout Switcher (com.doublden.layout-switcher) on my Mac. If you have computer control, use it; otherwise provide step-by-step instructions.

            1. Locate the running or installed Layout Switcher.app and open its Permissions page. Check which permissions are not confirmed.
            2. Ask for my confirmation before changing system permissions. Open System Settings → Privacy & Security and enable only two permissions for the current Layout Switcher.app: Accessibility (also called Device Management and Data Access in some macOS versions) and Input Monitoring. If already enabled but not recognized, after my confirmation remove only this utility's stale entries, add the current .app, and restart it if needed.
            3. Leave passwords, Touch ID and other system confirmations to me. Do not disable macOS protections, grant other access, or change other apps' settings. Do not read personal text or passwords.
            4. Return to Layout Switcher, click Check, and confirm accessibility, event posting, and event listening. Report exactly what remains missing. Test RU/EN with a short non-sensitive example in an empty local document if I authorize the test.
            """
        )
    }
    static let github = URL(string: "https://github.com/doublden")!
    static let copyright = "© 2027 doublden"
}
