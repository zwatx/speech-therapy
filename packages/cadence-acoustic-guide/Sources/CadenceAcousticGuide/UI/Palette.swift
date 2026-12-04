import SwiftUI

/// Paper-and-ink palette matching Cadence's editorial style:
/// warm paper, deep ink, a single tomato accent, and calm green for the target band.
/// No purple anywhere.
struct AcousticGuidePalette: Sendable {
    let paper: Color
    let ink: Color
    let muted: Color
    let track: Color
    let hairline: Color
    let accent: Color
    let target: Color
    let targetBandFill: Color

    init(colorScheme: ColorScheme) {
        switch colorScheme {
        case .dark:
            self.paper = Color(red: 0x14 / 255.0, green: 0x12 / 255.0, blue: 0x0F / 255.0)
            self.ink = Color(red: 0xF3 / 255.0, green: 0xEE / 255.0, blue: 0xE4 / 255.0)
            self.muted = Color(red: 0xA7 / 255.0, green: 0x9F / 255.0, blue: 0x92 / 255.0)
            self.track = Color(red: 0x26 / 255.0, green: 0x22 / 255.0, blue: 0x1D / 255.0)
            self.hairline = Color(red: 0x2E / 255.0, green: 0x2A / 255.0, blue: 0x24 / 255.0)
            self.accent = Color(red: 0xF0 / 255.0, green: 0x7A / 255.0, blue: 0x52 / 255.0) // Tomato
            self.target = Color(red: 0x6F / 255.0, green: 0xCF / 255.0, blue: 0x97 / 255.0) // Green
            self.targetBandFill = Color(red: 0x18 / 255.0, green: 0x29 / 255.0, blue: 0x1D / 255.0)
        default:
            self.paper = Color(red: 0xF6 / 255.0, green: 0xF2 / 255.0, blue: 0xEA / 255.0)
            self.ink = Color(red: 0x1C / 255.0, green: 0x1A / 255.0, blue: 0x16 / 255.0)
            self.muted = Color(red: 0x6B / 255.0, green: 0x64 / 255.0, blue: 0x59 / 255.0)
            self.track = Color(red: 0xE8 / 255.0, green: 0xE1 / 255.0, blue: 0xD5 / 255.0)
            self.hairline = Color(red: 0xE2 / 255.0, green: 0xDB / 255.0, blue: 0xCE / 255.0)
            self.accent = Color(red: 0xBC / 255.0, green: 0x42 / 255.0, blue: 0x19 / 255.0) // Tomato
            self.target = Color(red: 0x2E / 255.0, green: 0x7A / 255.0, blue: 0x4C / 255.0) // Green
            self.targetBandFill = Color(red: 0xD7 / 255.0, green: 0xEB / 255.0, blue: 0xDC / 255.0)
        }
    }
}
