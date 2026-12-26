//
//  SystemSpeechEngine.swift
//  R-Flashcards
//
//  系统引擎：AVSpeechSynthesizer，含 Premium / Enhanced 音色与 Personal Voice（只用于英语）。
//  实时播放，返回 `.live`；`synthesize` 在朗读结束（或任务取消）后返回。
//

import Foundation
import AVFoundation

nonisolated enum SystemVoiceQuality: Int, Comparable, Sendable {
    case `default` = 1, enhanced = 2, premium = 3

    init(_ quality: AVSpeechSynthesisVoiceQuality) {
        switch quality {
        case .premium: self = .premium
        case .enhanced: self = .enhanced
        default: self = .default
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// 设置页使用的音色信息
nonisolated struct SystemVoiceInfo: Sendable, Equatable, Identifiable {
    var id: String
    var name: String
    /// BCP-47，如 en-US
    var language: String
    var quality: SystemVoiceQuality
    var isPersonalVoice: Bool
    /// 「新奇」音色（Bells、Bad News 等），不适合朗读
    var isNovelty: Bool

    init(id: String, name: String, language: String, quality: SystemVoiceQuality, isPersonalVoice: Bool, isNovelty: Bool = false) {
        self.id = id
        self.name = name
        self.language = language
        self.quality = quality
        self.isPersonalVoice = isPersonalVoice
        self.isNovelty = isNovelty
    }

    init(_ voice: AVSpeechSynthesisVoice) {
        self.init(id: voice.identifier, name: voice.name, language: voice.language,
                  quality: SystemVoiceQuality(voice.quality),
                  isPersonalVoice: voice.voiceTraits.contains(.isPersonalVoice),
                  isNovelty: voice.voiceTraits.contains(.isNoveltyVoice))
    }
}

nonisolated struct SystemSpeechEngine: SpeechEngine {
    let id = AppConfig.Speech.systemEngineID
    private let speaker: SystemSpeechSpeaker

    @MainActor init(speaker: SystemSpeechSpeaker = SystemSpeechSpeaker()) {
        self.speaker = speaker
    }

    func synthesize(_ request: SpeechRequest, rate: Double) async throws -> SpeechOutput {
        try await speaker.speak(request.text, language: request.language,
                                voiceID: request.profile.voiceID, rate: Self.utteranceRate(for: rate))
        return .live
    }

    // MARK: 语速映射

    /// 播放倍速 → `AVSpeechUtterance.rate`：慢于 1× 时按实测对照表插值（AppConfig.Speech.systemRateCalibration；
    /// rate 与实际语速不成正比，0.5× 达不到，取最慢），快于 1× 时按比例放大；结果限制在系统允许范围内
    static func utteranceRate(for rate: Double) -> Float {
        let points = AppConfig.Speech.systemRateCalibration
        let mapped: Float
        if rate >= 1 {
            mapped = AVSpeechUtteranceDefaultSpeechRate * Float(rate)
        } else if let upper = points.firstIndex(where: { $0.speed >= rate }), upper > 0 {
            let a = points[upper - 1], b = points[upper]
            let t = Float((rate - a.speed) / (b.speed - a.speed))
            mapped = a.utteranceRate + t * (b.utteranceRate - a.utteranceRate)
        } else {
            mapped = points.first?.utteranceRate ?? AVSpeechUtteranceMinimumSpeechRate
        }
        return min(max(mapped, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
    }

    // MARK: 音色

    /// 该语言可用的音色，按质量排序（premium > enhanced > default）；同质量时与语言默认地区一致的优先，再按名称。
    /// 不含新奇音色；Personal Voice 只用于英语
    static func sortedVoices(_ voices: [SystemVoiceInfo], for language: Language) -> [SystemVoiceInfo] {
        let preferredLocale = language.localeIdentifier
        return voices
            .filter { Self.matches($0.language, language) && !$0.isNovelty && (!$0.isPersonalVoice || language == .en) }
            .sorted { a, b in
                if a.quality != b.quality { return a.quality > b.quality }
                let aLocale = a.language == preferredLocale, bLocale = b.language == preferredLocale
                if aLocale != bLocale { return aLocale }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    /// 该语言的系统音色列表（Personal Voice 只有在已授权时才会出现）
    static func voices(for language: Language) -> [SystemVoiceInfo] {
        sortedVoices(AVSpeechSynthesisVoice.speechVoices().map(SystemVoiceInfo.init), for: language)
    }

    /// 自动选择时的最佳音色：不含 Personal Voice（需要用户在设置中明确选择）
    static func bestVoiceID(in voices: [SystemVoiceInfo], for language: Language) -> String? {
        sortedVoices(voices, for: language).first { !$0.isPersonalVoice }?.id
    }

    /// BCP-47 代码属于该语言（`en`、`en-GB` 都算英语）
    static func matches(_ code: String, _ language: Language) -> Bool {
        code == language.rawValue || code.hasPrefix(language.rawValue + "-")
    }

    /// voiceID 为空、已不可用，或不属于该语言 / 不允许用于该语言时，回退到该语言的最佳音色
    static func resolveVoice(voiceID: String, language: Language) -> AVSpeechSynthesisVoice? {
        if !voiceID.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: voiceID),
           !sortedVoices([SystemVoiceInfo(voice)], for: language).isEmpty {
            return voice
        }
        let all = AVSpeechSynthesisVoice.speechVoices()
        if let best = bestVoiceID(in: all.map(SystemVoiceInfo.init), for: language),
           let voice = all.first(where: { $0.identifier == best }) {
            return voice
        }
        return AVSpeechSynthesisVoice(language: language.localeIdentifier)
    }

    // MARK: Personal Voice

    static var personalVoiceAuthorizationStatus: AVSpeechSynthesizer.PersonalVoiceAuthorizationStatus {
        AVSpeechSynthesizer.personalVoiceAuthorizationStatus
    }

    /// 请求 Personal Voice 授权（设置页调用）；授权后 `voices(for: .en)` 中会出现 Personal Voice
    static func requestPersonalVoiceAuthorization() async -> AVSpeechSynthesizer.PersonalVoiceAuthorizationStatus {
        await withCheckedContinuation { continuation in
            AVSpeechSynthesizer.requestPersonalVoiceAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }
}

/// 持有 AVSpeechSynthesizer（播放期间必须强引用），把朗读包装成可取消的 async 调用
@MainActor final class SystemSpeechSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    /// 正在朗读的 utterance（强引用）及其等待者
    private var pending: [ObjectIdentifier: (utterance: AVSpeechUtterance, continuation: CheckedContinuation<Void, Never>)] = [:]

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, language: Language, voiceID: String, rate: Float) async throws {
        try Task.checkCancellation()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = SystemSpeechEngine.resolveVoice(voiceID: voiceID, language: language)
        utterance.rate = rate
        let key = ObjectIdentifier(utterance)
        // 保险：代理回调（didFinish / didCancel）因系统中断等原因没有到达时，不让等待者永远挂起
        let watchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(AppConfig.Speech.systemSpeechTimeout))
            guard !Task.isCancelled else { return }
            self?.stopSpeaking()
            self?.finish(key)
        }
        defer { watchdog.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending[key] = (utterance, continuation)
                synthesizer.speak(utterance)
            }
        } onCancel: {
            Task { @MainActor in self.stopSpeaking() }
        }
        try Task.checkCancellation()
    }

    func stopSpeaking() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func finish(_ key: ObjectIdentifier) {
        pending.removeValue(forKey: key)?.continuation.resume()
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in self.finish(key) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in self.finish(key) }
    }
}
