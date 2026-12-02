// AnyAnime/Branding.swift
import SwiftUI

extension Color {
    // AnPinime V8 Obsidian & Scarlet palette (synced with AnPinime-Projector v8.css)
    static let anpinimeAccent = Color(red: 0.957, green: 0.173, blue: 0.275)       // #F42C46
    static let anpinimeAccentDeep = Color(red: 0.722, green: 0.067, blue: 0.157)   // #B81128
    static let anpinimeWordmarkRed = Color(red: 0.980, green: 0.169, blue: 0.263)  // #FA2B43
    static let anpinimeWordmarkWhite = Color(red: 0.976, green: 0.980, blue: 0.988)// #F9FAFC
    static let anpinimeBackground = Color(red: 0.027, green: 0.035, blue: 0.051)   // #07090D
    static let anpinimeSurface = Color(red: 0.067, green: 0.078, blue: 0.110)      // #11141C
    static let anpinimeElevated = Color(red: 0.098, green: 0.114, blue: 0.153)     // #191D27
    static let anpinimeTextSecondary = Color(red: 0.608, green: 0.643, blue: 0.714)// #9BA4B6
    static let anpinimeGold = Color(red: 0.961, green: 0.773, blue: 0.094)         // #F5C518
}

/// Brand wordmark synced with Android/TV V8: scarlet "AnPi" + crisp white "nime".
struct AnPinimeWordmark: View {
    var size: CGFloat = 24
    var showShadow = false

    var body: some View {
        (Text("AnPi")
            .foregroundColor(.anpinimeWordmarkRed)
            .tracking(-size * 0.045)
        + Text("nime")
            .foregroundColor(.anpinimeWordmarkWhite)
            .tracking(-size * 0.045))
            .font(.system(size: size, weight: .black, design: .default))
            .lineLimit(1)
            .fixedSize()
            .shadow(color: showShadow ? .black.opacity(0.75) : .clear, radius: showShadow ? 8 : 0, y: showShadow ? 2 : 0)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("AnPinime")
    }
}

/// Compact red-and-white ring spinner synced with Android V8 `.source-loading`.
struct AnPinimeSpinner: View {
    var size: CGFloat = 38
    var lineWidth: CGFloat = 4
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.anpinimeWordmarkWhite.opacity(0.92), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: 0.5)
                .stroke(Color.anpinimeAccent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(rotating ? 360 : 0))
        .onAppear {
            guard !reduceMotion, !rotating else { return }
            withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) {
                rotating = true
            }
        }
        .onDisappear {
            rotating = false
        }
        .accessibilityLabel("Đang tải")
    }
}
