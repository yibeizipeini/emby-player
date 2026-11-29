import SwiftUI

/// App-wide soft gradient backdrop so the Liquid Glass surfaces have
/// something colourful to refract.
struct AppBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LinearGradient(
            colors: scheme == .dark
                ? [Color(red: 0.08, green: 0.08, blue: 0.10), Color.black]
                : [Color.white, Color(red: 0.95, green: 0.95, blue: 0.97)],
            startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}

extension View {
    /// Rounded Liquid Glass card surface.
    func glassCard(cornerRadius: CGFloat = 22) -> some View {
        self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius))
    }

    /// Small Liquid Glass chip (labels, badges).
    func glassChip() -> some View {
        self.glassEffect(.regular, in: Capsule())
    }
}
