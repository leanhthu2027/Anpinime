// AnyAnime/LibraryTransition.swift
import SwiftUI

/// Short native transition synced with AnPinime V8 obsidian & scarlet branding.
struct LibraryTransition: View {
    let from: String
    let to: String
    let intro: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started = Date()
    var duration: Double { reduceMotion ? 0.30 : (intro ? 1.4 : 0.72) }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60)) { timeline in
            let progress = min(1, max(0, timeline.date.timeIntervalSince(started) / duration))
            let reveal = min(1, progress / 0.55)
            let eased = reveal * reveal * (3 - 2 * reveal)

            ZStack {
                Color.anpinimeBackground.ignoresSafeArea()
                Circle()
                    .fill(Color.anpinimeAccent.opacity(0.20 * eased))
                    .frame(width: 280, height: 280)
                    .blur(radius: 64)

                VStack(spacing: 14) {
                    AnPinimeWordmark(size: 36, showShadow: true)
                        .scaleEffect(reduceMotion ? 1.0 : (0.90 + 0.10 * eased))
                        .opacity(eased)

                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [.anpinimeAccentDeep, .anpinimeAccent, .anpinimeWordmarkWhite],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: reduceMotion ? 72 : (16 + 56 * eased), height: 3)
                        .opacity(eased)

                    Text((intro ? "ANPINIME" : to).uppercased())
                        .font(.system(size: 12, weight: .bold))
                        .tracking(5)
                        .foregroundStyle(Color.anpinimeTextSecondary)
                        .opacity(eased)
                }
            }
        }
        .allowsHitTesting(true)
        .accessibilityLabel(intro ? "AnPinime đang mở" : "Đang chuyển thư viện")
    }
}
