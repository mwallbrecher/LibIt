import SwiftUI
import UIKit

/// Visual language: clean, white, modern. Garamond for brand/headings, Inter for body.
/// Fonts fall back gracefully (serif / system) until the .ttf files are added — drop
/// EB Garamond + Inter into `ios/Fonts/`, add them to the target, and list them under
/// UIAppFonts (see README), and these helpers pick them up automatically.
enum Theme {
    // Palette — white-first with a warm terracotta accent.
    static let bg        = Color.white
    static let surface   = Color(hex: 0xF7F7F5)
    static let ink       = Color(hex: 0x1A1A1A)
    static let inkSoft   = Color(hex: 0x8A8A8E)
    static let accent    = Color(hex: 0xE8643C)
    static let accentSoft = Color(hex: 0xFBE7DF)
    static let hairline  = Color(hex: 0xECECEC)

    // MARK: Fonts (graceful fallback)

    static func brand(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        if let name = available(["EBGaramond-Medium", "EBGaramond-Regular", "Garamond"]) {
            return .custom(name, size: size)
        }
        return .system(size: size, weight: weight, design: .serif)
    }

    static func body(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        if let name = available(["Inter-Regular", "Inter"]) {
            return .custom(name, size: size).weight(weight)
        }
        return .system(size: size, weight: weight, design: .default)
    }

    private static func available(_ names: [String]) -> String? {
        names.first { UIFont(name: $0, size: 12) != nil }
    }
}

extension Color {
    init(hex: UInt, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

/// Custom emoji map pin (free — MapKit Annotation renders any SwiftUI view locally).
struct MapPin: View {
    let emoji: String
    var body: some View {
        Text(emoji)
            .font(.system(size: 17))
            .frame(width: 34, height: 34)
            .background(Circle().fill(.white))
            .overlay(Circle().stroke(Theme.accent, lineWidth: 2))
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }
}

/// Soft card container used across the gallery.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .background(Theme.bg)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.05), radius: 10, y: 4)
    }
}
