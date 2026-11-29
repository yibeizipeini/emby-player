import SwiftUI

/// App-wide soft gradient backdrop so the Liquid Glass surfaces have
/// something colourful to refract.
struct AppBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.10, green: 0.12, blue: 0.25),
                         Color(red: 0.35, green: 0.15, blue: 0.45),
                         Color(red: 0.05, green: 0.25, blue: 0.35)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle()
                .fill(Color.orange.opacity(0.35))
                .frame(width: 320, height: 320)
                .blur(radius: 90)
                .offset(x: -120, y: -260)
            Circle()
                .fill(Color.cyan.opacity(0.30))
                .frame(width: 300, height: 300)
                .blur(radius: 90)
                .offset(x: 140, y: 300)
        }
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
