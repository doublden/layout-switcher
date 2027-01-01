import Foundation
@main
struct SoundTests {
    static func main() {
        let standard: (SwitchSound) -> Bool = { $0 != .off && !$0.isLocal }
        let all: (SwitchSound) -> Bool = { $0 != .off }
        let none: (SwitchSound) -> Bool = { _ in false }
        var checks = 0
        func check(_ value: Bool, _ name: String) {
            precondition(value, name)
            checks += 1
        }
        check(SwitchSound.availableCases(hasResource: standard) == [.off, .soft, .tick, .chime], "public pack")
        check(SwitchSound.availableCases(hasResource: all).count == 8, "local pack + originals + off")
        check(SwitchSound.availableCases(hasResource: none) == [.off], "no resources")
        check(SwitchSound.resolved("local-spring", hasResource: standard) == .soft, "private preference on public build")
        check(SwitchSound.resolved("local-spring", hasResource: all) == .spring, "private preference in private build")
        check(SwitchSound.resolved("off", hasResource: none) == .off, "off remains off")
        check(SwitchSound.resolved("tick", hasResource: all) == .tick, "prior preference kept")
        check(SwitchSound.resolved("unknown", hasResource: standard) == .soft, "invalid preference fallback")
        check(SwitchSound.resolved(nil, hasResource: none) == .off, "no resource fallback")
        for sound in SwitchSound.allCases {
            check(!sound.title(in: .russian).isEmpty && !sound.title(in: .english).isEmpty, "localized sound name")
        }
        print("Sound options: \(checks)/\(checks) checks passed")
    }
}
