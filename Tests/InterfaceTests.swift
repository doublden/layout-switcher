import Foundation

@main
struct InterfaceTests {
    static func main() {
        var count = 0
        func check(_ condition: Bool, _ name: String) {
            guard condition else { fatalError("FAIL: \(name)") }
            count += 1
        }
        check(InterfaceLanguage(rawValue: "en")?.text("Да", "Yes") == "Yes", "English choice")
        check(InterfaceLanguage(rawValue: "ru")?.text("Да", "Yes") == "Да", "Russian choice")
        check(InterfaceLanguage(rawValue: "fr") == nil, "Unsupported choice")
        var trigger = EasterEggTrigger()
        for i in 0..<9 { check(!trigger.tap(at: Double(i) * 0.4), "No early activation \(i)") }
        check(trigger.tap(at: 3.6), "Tenth fast tap")
        check(!trigger.tap(at: 3.7), "Counter resets after trigger")
        trigger.reset()
        for i in 0..<15 { check(!trigger.tap(at: Double(i) * 1.3), "Slow taps never activate") }
        trigger.reset()
        for i in 0..<10 { check(!trigger.tap(at: Double(i) * 0.75), "Total window exceeded") }
        trigger.reset()
        for i in 0..<9 { _ = trigger.tap(at: Double(i) * 0.2) }
        check(!trigger.tap(at: 7), "Long pause resets sequence")
        trigger.reset()
        for i in 0..<9 { _ = trigger.tap(at: Double(i) * 0.2) }
        trigger.reset()
        check(!trigger.tap(at: 1.9), "Navigation resets sequence")
        for language in InterfaceLanguage.allCases {
            let prompt = PermissionAssistant.prompt(in: language)
            check(prompt.contains("com.doublden.layout-switcher"), "Prompt names exact app")
            check(prompt.contains("Layout Switcher.app"), "Prompt identifies current bundle")
            check(prompt.contains("Touch ID"), "User controls authentication")
            check(!prompt.contains("/Users/"), "No personal paths")
            check(PermissionAssistant.instructions(in: language).count > 60, "Instructions provided")
            check(PermissionAssistant.title(in: language).count > 10, "Assistant title provided")
        }
        check(PermissionAssistant.github.absoluteString == "https://github.com/doublden", "GitHub profile")
        check(PermissionAssistant.copyright == "© 2027 doublden", "Copyright")
        print("Interface: \(count)/\(count) checks passed")
    }
}
