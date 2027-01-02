import Foundation

@main
struct GlassActionTests {
    static func main() {
        func luminance(_ rgb: GlassActionPalette.RGB) -> Double {
            func linear(_ x: Double) -> Double {
                x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.r) + 0.7152 * linear(rgb.g) + 0.0722 * linear(rgb.b)
        }
        var count = 0
        var minimum = Double.infinity
        for dark in [false, true] {
            for enabled in [false, true] {
                for haunted in [false, true] {
                    for pressed in [false, true] {
                        let p = GlassActionPalette.resolve(dark: dark, enabled: enabled, haunted: haunted, pressed: pressed)
                        // Test the surface over both extreme backdrop colors
                        // and with Reduce Transparency / Increased Contrast.
                        for alpha in [p.opacity, 1] {
                            for base in [0.0, 1.0] {
                                let a = luminance(p.text)
                                let b = luminance(.init(
                                    r: p.surface.r * alpha + base * (1-alpha),
                                    g: p.surface.g * alpha + base * (1-alpha),
                                    b: p.surface.b * alpha + base * (1-alpha)))
                                let ratio = (max(a,b) + 0.05) / (min(a,b) + 0.05)
                                guard ratio >= 4.5 else { fatalError("Insufficient contrast: \(ratio)") }
                                minimum = min(minimum, ratio)
                                count += 1
                            }
                        }
                    }
                }
            }
        }
        print("Glass action contrast: \(count)/\(count), minimum \(String(format: "%.2f", minimum)):1")
    }
}
