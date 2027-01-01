import AppKit
import Foundation

/// Optional macOS dictionary. It is used only for individual, already buffered
/// candidate words. No learning, text replacement, logging, or history.
final class SystemWordRecognizer {
    private var usable = Set<LayoutLanguage>()
    private var prepared = false
    private var checker: NSSpellChecker?

    var description: String {
        usable.count == 2 ? "Системные и локальные словари доступны" : "Локальный словарь (ограниченный)"
    }

    func prepare() {
        guard !prepared else { return }
        prepared = true
        let service = NSSpellChecker.shared
        checker = service
        let available = service.availableLanguages
        for language in [LayoutLanguage.english, .russian] {
            let code = language == .english ? "en" : "ru"
            guard available.contains(code) else { continue }
            let valid = language == .english ? "hello" : "привет"
            let invalid = language == .english ? "qzxqvvzzqx" : "щжъщжжцъщ"
            // A failed spell service can report every word as correct.
            // Never rely on it without a known-valid and known-invalid probe.
            guard check(valid, code: code) == true, check(invalid, code: code) == false else { continue }
            usable.insert(language)
        }
    }

    func isKnown(_ word: String, language: LayoutLanguage) -> Bool? {
        guard usable.contains(language) else { return nil }
        let start = Date()
        let result = check(word, code: language == .english ? "en" : "ru")
        // Keep the event tap responsive. Drop the supplemental source if the
        // spell service is unusually slow; fallback never guesses unknown words.
        if Date().timeIntervalSince(start) > 0.055 {
            usable.remove(language)
            return nil
        }
        return result
    }

    private func check(_ word: String, code: String) -> Bool? {
        guard let checker else { return nil }
        var count = 0
        let result = checker.checkSpelling(of: word, startingAt: 0, language: code,
                                           wrap: false, inSpellDocumentWithTag: 0, wordCount: &count)
        guard count <= 1 else { return nil }
        return result.location == NSNotFound
    }
}
