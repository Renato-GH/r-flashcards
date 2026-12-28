//
//  SpeakButton.swift
//  R-Flashcards
//
//  朗读按钮：点击播放 1×（播放中再点停止）；可选的慢速按钮播放 0.5×；长按 / 右键菜单可选任意档位。
//  本按钮最近一次播放若回退到系统语音，旁边显示一个小提示图标。
//

import SwiftUI

struct SpeakButton: View {
    @Environment(AppServices.self) private var services

    let text: String
    let language: Language
    /// 是否额外显示慢速按钮
    var showsSlowButton: Bool = false
    /// 单词用浅强调色圆底；例句、原句用无底色的次要样式
    var prominent: Bool = true

    @State private var playingSpeed: PlaybackSpeed?
    @State private var fallbackReason: String?
    /// 区分每次播放，避免被打断的旧播放覆盖新状态
    @State private var playID: UUID?

    var body: some View {
        HStack(spacing: AppConfig.Layout.stackSpacing) {
            Button { toggle(.normal) } label: {
                Label("Read Aloud", systemImage: playingSpeed == .normal ? "speaker.wave.2.fill" : "speaker.wave.2")
            }
            .symbolEffect(.variableColor.iterative, isActive: playingSpeed == .normal)
            .buttonStyle(SpeakIconButtonStyle(prominent: prominent))
            .help(Self.speakHelp)
            .contextMenu {
                ForEach(AppConfig.Speech.speeds.reversed(), id: \.self) { speed in
                    Button(Self.title(for: speed)) { toggle(speed, forcePlay: true) }
                }
            }

            if showsSlowButton {
                Button { toggle(SpeechConfig.slowSpeed) } label: {
                    Label("Read Slowly", systemImage: "tortoise")
                }
                .symbolEffect(.pulse, isActive: playingSpeed == SpeechConfig.slowSpeed)
                .buttonStyle(SpeakIconButtonStyle(prominent: false))
                .help("Read slowly \(Self.title(for: SpeechConfig.slowSpeed))")
            }

            if let fallbackReason {
                Image(systemName: "exclamationmark.triangle")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
                    .help(fallbackReason)
                    .accessibilityLabel(fallbackReason)
            }
        }
        .labelStyle(.iconOnly)
        // 图标随设置字号缩放
        .appFont(prominent ? .title3 : .body)
        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        // 按钮消失（切换卡片、离开页面）时停止自己正在进行的朗读
        .onDisappear { stopIfPlaying() }
        .onChange(of: text) {
            stopIfPlaying()
            fallbackReason = nil
        }
    }

    private func stopIfPlaying() {
        guard playID != nil else { return }
        services.speech.stop()
        playingSpeed = nil
        playID = nil
    }

    private func toggle(_ speed: PlaybackSpeed, forcePlay: Bool = false) {
        if playingSpeed == speed, !forcePlay {
            services.speech.stop()
            playingSpeed = nil
            playID = nil
            return
        }
        let speech = services.speech
        let id = UUID()
        playID = id
        playingSpeed = speed
        Task {
            // 用本次播放自己的结果，而不是播放器全局的「最近一次」
            let reason = await speech.play(text, language: language, speed: speed)
            guard playID == id else { return }
            fallbackReason = reason
            playingSpeed = nil
            playID = nil
        }
    }

    #if os(macOS)
    private static let speakHelp = String(localized: "Read at 1×. Right-click for 0.75× or 0.5×")
    #else
    private static let speakHelp = String(localized: "Read at 1×. Touch and hold for 0.75× or 0.5×")
    #endif

    private static func title(for speed: PlaybackSpeed) -> String {
        speed.rawValue.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}
