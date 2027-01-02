import SwiftUI

/// Explicit light/dark colors avoid relying on the system's interpretation of
/// `.secondary` as a prominent button tint. The translucent surface stays
/// legible over both light and dark glass backgrounds.
struct GlassActionPalette {
    struct RGB {
        var r: Double
        var g: Double
        var b: Double
        var color: Color { Color(red: r, green: g, blue: b) }
        func adjusted(_ amount: Double) -> RGB {
            RGB(r: min(1, max(0, r + amount)),
                g: min(1, max(0, g + amount)),
                b: min(1, max(0, b + amount)))
        }
    }

    let text: RGB
    let surface: RGB
    let opacity: Double

    static func resolve(dark: Bool, enabled: Bool, haunted: Bool, pressed: Bool) -> GlassActionPalette {
        if haunted {
            return GlassActionPalette(text: RGB(r: 1, g: 1, b: 1),
                surface: RGB(r: 0.60, g: 0.05, b: 0.09), opacity: 1)
        }
        let text = dark ? RGB(r: 0.96, g: 0.97, b: 0.98) : RGB(r: 0.12, g: 0.13, b: 0.15)
        let surface: RGB
        if enabled {
            surface = dark ? RGB(r: 0.24, g: 0.25, b: 0.27) : RGB(r: 0.88, g: 0.89, b: 0.91)
        } else {
            surface = dark ? RGB(r: 0.12, g: 0.25, b: 0.40) : RGB(r: 0.78, g: 0.88, b: 0.98)
        }
        let press = pressed ? (dark ? 0.045 : -0.055) : 0
        return GlassActionPalette(text: text, surface: surface.adjusted(press), opacity: 0.90)
    }
}

struct GlassActionStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    let enabled: Bool
    let haunted: Bool

    func makeBody(configuration: Configuration) -> some View {
        let palette = GlassActionPalette.resolve(dark: colorScheme == .dark,
            enabled: enabled, haunted: haunted, pressed: configuration.isPressed)
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        configuration.label
            .foregroundStyle(palette.text.color)
            .background {
                shape.fill(palette.surface.color.opacity(contrast == .increased ? 1 : palette.opacity))
            }
            .overlay {
                shape.strokeBorder(palette.text.color.opacity(contrast == .increased ? 0.35 : 0.13), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
    }
}
