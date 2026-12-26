//
//  SpeechInterfaces.swift
//  R-Flashcards
//
//  语音服务接口。
//

import Foundation

nonisolated struct VoiceProfile: Codable, Sendable, Equatable {
    /// `AppConfig.Speech.systemEngineID` 或 `httpEngineID`
    var engineID: String
    /// 系统引擎：AVSpeechSynthesisVoice.identifier（空串 = 该语言默认音色）；HTTP 引擎：服务商音色 ID
    var voiceID: String
    var model: String?
    var baseURL: URL?
    /// HTTP 引擎的密钥账号；nil 时用 StepFun 账号
    var keychainAccount: String? = nil
    /// 朗读指令（`instructions`）；HTTP 引擎在 nil 时不发送
    var instructions: String? = nil
}

nonisolated struct SpeechRequest: Sendable, Equatable {
    var text: String
    var language: Language
    var profile: VoiceProfile
}

nonisolated enum SpeechOutput: Sendable, Equatable {
    /// 已合成的音频文件（可缓存）
    case file(URL)
    /// 引擎直接实时播放（系统引擎 / Personal Voice）
    case live
}

nonisolated protocol SpeechEngine: Sendable {
    var id: String { get }
    func synthesize(_ request: SpeechRequest, rate: Double) async throws -> SpeechOutput
}

@MainActor protocol SpeechPlayer: AnyObject {
    /// 播放结束（或被 stop）后返回；返回值是**本次**回退到系统语音的原因（没有回退时为 nil）
    @discardableResult func play(_ text: String, language: Language, speed: PlaybackSpeed) async -> String?
    func stop()
    /// 后台预生成音频（只对可缓存的引擎生效），失败静默
    func prefetch(_ texts: [String], language: Language)
}
