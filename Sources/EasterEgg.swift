import SwiftUI

/// A short, entirely local visual gag. No flashing, sounds, or input interception.
struct EasterEggRain: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let glyphs = Array("∆ϟΞƷ⟊⌁⟁⟟⍜⍟⟡⧗⫶⫷⟐ꙮⱷɸʬ⦿")

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { timeline in
            Canvas { context, size in
                let t = reduceMotion ? 0.0 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 600)
                let columns = max(1, Int(size.width / 15))
                for column in 0..<columns {
                    let x = CGFloat(column) * 15 + 7
                    let span = Double(size.height) + 190
                    let head = (t * (48 + Double(column % 7) * 15) + Double(column * 83)).truncatingRemainder(dividingBy: span) - 45
                    for row in 0..<12 {
                        let y = head - Double(row * 15)
                        guard y >= -12, y <= size.height + 12 else { continue }
                        let index = (column * 7 + row * 11 + Int(t * 4)) % glyphs.count
                        let color = row == 0 ? Color(red: 1, green: 0.67, blue: 0.52) : Color.red.opacity(0.85 - Double(row) * 0.055)
                        context.draw(Text(String(glyphs[index])).font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(color), at: CGPoint(x: x, y: y))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
