import AppKit

/// Original bundled cues, plus optional user-owned local sound files.
/// The local pack is never included in the normal distribution build.
enum SwitchSound: String, CaseIterable, Identifiable {
    case off, soft, tick, chime
    case spring = "local-spring", lamp = "local-lamp", room = "local-room", press = "local-press"

    var id: String { rawValue }

    var isLocal: Bool {
        switch self {
        case .spring, .lamp, .room, .press: true
        default: false
        }
    }
    func title(in language: InterfaceLanguage) -> String {
        switch self {
        case .off: return language.text("Без звука", "Off")
        case .soft: return language.text("Мягкий щелчок", "Soft click")
        case .tick: return language.text("Лёгкое касание", "Gentle tap")
        case .chime: return language.text("Стекло", "Glass")
        case .spring: return language.text("Пружинный переключатель", "Spring switch")
        case .lamp: return language.text("Щелчок лампы", "Lamp switch")
        case .room: return language.text("Комнатный выключатель", "Room switch")
        case .press: return language.text("Нажатие кнопки", "Button press")
        }
    }

    private var resourceURL: URL? {
        guard self != .off else { return nil }
        return Bundle.main.url(forResource: rawValue, withExtension: "wav",
                               subdirectory: isLocal ? "LocalSounds" : "Sounds")
    }

    // The injectable predicate keeps filtering and preference fallback testable.
    static func availableCases(hasResource: (SwitchSound) -> Bool) -> [SwitchSound] {
        allCases.filter { $0 == .off || hasResource($0) }
    }
    static var availableCases: [SwitchSound] {
        availableCases { $0.resourceURL != nil }
    }
    static func resolved(_ raw: String?, hasResource: (SwitchSound) -> Bool) -> SwitchSound {
        if let raw, let value = Self(rawValue: raw), value == .off || hasResource(value) {
            return value
        }
        return hasResource(.soft) ? .soft : (availableCases(hasResource: hasResource).first { $0 != .off } ?? .off)
    }
    static func resolved(_ raw: String?) -> SwitchSound {
        resolved(raw) { $0.resourceURL != nil }
    }

    private static var cache: [SwitchSound: NSSound] = [:]

    static func play(_ sound: SwitchSound) {
        guard sound != .off else { return }
        // Play on the main run loop, after the event tap has returned.
        DispatchQueue.main.async {
            if cache[sound] == nil, let url = sound.resourceURL {
                cache[sound] = NSSound(contentsOf: url, byReference: false)
            }
            guard let effect = cache[sound] else { return }
            if effect.isPlaying { effect.stop() }
            effect.play()
        }
    }
}
