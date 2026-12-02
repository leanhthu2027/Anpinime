// AnyAnime/AppSettingsView.swift
import SwiftUI

struct AppSettingsView: View {
    @EnvironmentObject private var service: AnimeService
    var onChooseLibrary: (() -> Void)? = nil
    @AppStorage("AnPinime.automaticPiP") private var automaticPiP = true
    @AppStorage("AnPinime.autoNext") private var autoNext = true
    @AppStorage("AnPinime.rememberSpeed") private var rememberSpeed = true
    @AppStorage("AnPinime.skipSeconds") private var skipSeconds = 10

    var body: some View {
        Form {
            Section {
                VStack(spacing: 12) {
                    AnPinimeWordmark(size: 36, showShadow: true)
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [.anpinimeAccentDeep, .anpinimeAccent, .anpinimeWordmarkWhite],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: 60, height: 3)
                    Text("Anime và điện ảnh. Một nơi dành cho bạn.")
                        .font(.subheadline).foregroundColor(.anpinimeTextSecondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 18)
            }
            Section("Thư viện") {
                LabeledContentCompat(title: "Nguồn đang chọn", value: service.source.title)
                if let onChooseLibrary {
                    Button(action: onChooseLibrary) { Label("Đổi thư viện", systemImage: "square.grid.2x2") }
                }
                Button {
                    Task { await service.loadHome(forceDomainRefresh: true) }
                } label: {
                    Label("Làm mới danh sách phim", systemImage: "arrow.clockwise")
                }
                .disabled(service.homeLoading)
            }
            Section("Trải nghiệm xem") {
                Toggle("PiP khi rời ứng dụng", isOn: $automaticPiP)
                Toggle("Tự phát tập tiếp theo", isOn: $autoNext)
                Toggle("Ghi nhớ tốc độ phát", isOn: $rememberSpeed)
                Picker("Tua nhanh / tua lại", selection: $skipSeconds) {
                    ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) giây").tag($0) }
                }
            }
            Section("Giới thiệu") {
                LabeledContentCompat(title: "Ứng dụng", value: "AnPinime")
                LabeledContentCompat(title: "Phiên bản", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.9.4")
                LabeledContentCompat(title: "Tác giả", value: "KingLTN")
                Text("Khám phá anime và phim, chọn nguồn yêu thích và tận hưởng từng khung hình.")
                    .font(.footnote).foregroundColor(.secondary)
                Link(destination: URL(string: "https://t.me/kingltnn")!) {
                    HStack(spacing: 12) {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(Color(red: 0.13, green: 0.67, blue: 0.91), in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Telegram").font(.headline)
                            Text("@kingltnn").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                    .cinemaGlass(cornerRadius: 20, interactive: true)
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Cài đặt")
    }
}

private struct LabeledContentCompat: View {
    let title: String
    let value: String
    var body: some View { HStack { Text(title); Spacer(); Text(value).foregroundColor(.secondary) } }
}
