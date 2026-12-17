import SwiftUI

enum Theme {
    static let accent = Color(red: 0.68, green: 0.82, blue: 0.52)
    static let accentInk = Color(red: 0.11, green: 0.17, blue: 0.06)
    static let bgBase = Color(red: 0.04, green: 0.055, blue: 0.04)
    static let bgGlow = Color(red: 0.17, green: 0.27, blue: 0.10)
    static let card = Color.white.opacity(0.055)
    static let stroke = Color.white.opacity(0.09)
    static let textSecondary = Color.white.opacity(0.55)
}

extension Font {
    static func app(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

struct AppBackground: View {
    var body: some View {
        ZStack {
            Theme.bgBase
            RadialGradient(colors: [Theme.bgGlow.opacity(0.75), .clear],
                           center: .init(x: 0.9, y: 0.55), startRadius: 20, endRadius: 520)
            RadialGradient(colors: [Theme.bgGlow.opacity(0.35), .clear],
                           center: .init(x: 0.0, y: 0.0), startRadius: 10, endRadius: 380)
        }
        .ignoresSafeArea()
    }
}

extension View {
    func glassCard(corner: CGFloat = 28) -> some View {
        background(Theme.card, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
                .stroke(Theme.stroke, lineWidth: 1))
    }

    /// Standard chrome for a tab's root screen.
    func appScreen() -> some View {
        background(AppBackground())
            .toolbar(.hidden, for: .navigationBar)
    }
}
