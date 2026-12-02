// AnyAnime/CinemaGlass.swift
import SwiftUI

extension View {
    @ViewBuilder
    func cinemaGlass(cornerRadius: CGFloat = 24, interactive: Bool = false, selected: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if interactive {
                self.glassEffect(.regular.tint(selected ? .anpinimeAccent.opacity(0.32) : .clear).interactive(),
                                 in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else {
                self.glassEffect(.regular.tint(selected ? .anpinimeAccent.opacity(0.24) : .clear),
                                 in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        } else {
            self.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(selected ? Color.anpinimeAccent.opacity(0.6) : Color.white.opacity(0.13), lineWidth: 1)
                )
        }
        #else
        self.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(selected ? Color.anpinimeAccent.opacity(0.6) : Color.white.opacity(0.13), lineWidth: 1)
            )
        #endif
    }
}
