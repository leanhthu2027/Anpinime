// AnyAnime/IntroVideoView.swift
import SwiftUI

/// Native Retina 60/120fps AnPinime V8 intro without the center vertical divider bar.
struct IntroVideoView: View {
    let finished: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var glowVisible = false
    @State private var wordVisible = false
    @State private var redDotLanded = false
    @State private var whiteDotLanded = false
    @State private var barVisible = false
    @State private var completed = false
    @State private var sequenceTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            let fontSize = min(max(geo.size.width * 0.135, 44), 76)
            let dropDistance = max(140, fontSize * 3.0)

            ZStack {
                Color.black.ignoresSafeArea()

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.anpinimeAccent.opacity(0.24), Color.anpinimeAccentDeep.opacity(0.08), .clear],
                            center: .center,
                            startRadius: 8,
                            endRadius: fontSize * 3.2
                        )
                    )
                    .frame(width: fontSize * 6.4, height: fontSize * 6.4)
                    .scaleEffect(glowVisible ? 1.0 : 0.72)
                    .opacity(glowVisible ? 1.0 : 0.0)

                VStack(spacing: fontSize * 0.24) {
                    HStack(alignment: .firstTextBaseline, spacing: -fontSize * 0.042) {
                        Text("AnP")
                            .font(.system(size: fontSize, weight: .black))
                            .foregroundColor(.anpinimeWordmarkRed)

                        IntroDroppingILetter(
                            color: .anpinimeWordmarkRed,
                            size: fontSize,
                            dotOffset: redDotLanded ? 0 : -dropDistance,
                            dotOpacity: redDotLanded ? 1 : 0
                        )

                        Text("n")
                            .font(.system(size: fontSize, weight: .black))
                            .foregroundColor(.anpinimeWordmarkWhite)

                        IntroDroppingILetter(
                            color: .anpinimeWordmarkWhite,
                            size: fontSize,
                            dotOffset: whiteDotLanded ? 0 : -dropDistance,
                            dotOpacity: whiteDotLanded ? 1 : 0
                        )

                        Text("me")
                            .font(.system(size: fontSize, weight: .black))
                            .foregroundColor(.anpinimeWordmarkWhite)
                    }
                    .shadow(color: Color.anpinimeAccent.opacity(0.28), radius: 18, y: 0)
                    .offset(y: wordVisible ? 0 : 14)
                    .opacity(wordVisible ? 1 : 0)

                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [.anpinimeAccentDeep, .anpinimeAccent, .anpinimeWordmarkWhite],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: barVisible ? fontSize * 1.65 : 12, height: max(3.5, fontSize * 0.065))
                        .opacity(barVisible ? 0.95 : 0)
                        .shadow(color: Color.anpinimeAccent.opacity(0.45), radius: 10)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .accessibilityLabel("AnPinime đang khởi động")
        .onAppear { runSequence() }
        .onDisappear {
            sequenceTask?.cancel()
            sequenceTask = nil
        }
    }

    private func runSequence() {
        guard sequenceTask == nil else { return }
        if reduceMotion {
            glowVisible = true
            wordVisible = true
            redDotLanded = true
            whiteDotLanded = true
            barVisible = true
            sequenceTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 750_000_000)
                guard !Task.isCancelled else { return }
                complete()
            }
            return
        }

        sequenceTask = Task { @MainActor in
            withAnimation(.easeOut(duration: 0.7)) {
                glowVisible = true
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.timingCurve(0.22, 0.82, 0.20, 1.0, duration: 0.62)) {
                wordVisible = true
            }
            try? await Task.sleep(nanoseconds: 460_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.interpolatingSpring(stiffness: 250, damping: 16)) {
                redDotLanded = true
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.interpolatingSpring(stiffness: 250, damping: 16)) {
                whiteDotLanded = true
            }
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.42)) {
                barVisible = true
            }
            try? await Task.sleep(nanoseconds: 1_050_000_000)
            guard !Task.isCancelled else { return }
            complete()
        }
    }

    private func complete() {
        guard !completed else { return }
        completed = true
        finished()
    }
}

private struct IntroDroppingILetter: View {
    let color: Color
    let size: CGFloat
    let dotOffset: CGFloat
    let dotOpacity: Double

    var body: some View {
        Text("i")
            .font(.system(size: size, weight: .black))
            .foregroundColor(color)
            .mask(
                GeometryReader { geo in
                    let splitY = geo.size.height * 0.34
                    Path { p in
                        p.addRect(CGRect(x: 0, y: splitY, width: geo.size.width, height: geo.size.height - splitY))
                    }
                }
            )
            .overlay {
                Text("i")
                    .font(.system(size: size, weight: .black))
                    .foregroundColor(color)
                    .mask(
                        GeometryReader { geo in
                            let splitY = geo.size.height * 0.34
                            Path { p in
                                p.addRect(CGRect(x: -geo.size.width, y: -geo.size.height * 4, width: geo.size.width * 3, height: geo.size.height * 4 + splitY))
                            }
                        }
                    )
                    .offset(y: dotOffset)
                    .opacity(dotOpacity)
            }
    }
}
