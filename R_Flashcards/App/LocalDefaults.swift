//
//  LocalDefaults.swift
//  R-Flashcards
//
//  可选的本机默认值：Resources/LocalDefaults.json（Git 忽略，仓库里没有）。
//  只影响还没在设置里改过的项；不放密钥。文件不存在时全部用 AppConfig 的默认值。
//

import Foundation

nonisolated struct LocalDefaults: Decodable, Sendable {
    struct Voice: Decodable, Sendable {
        /// `AppConfig.Speech` 里的引擎 ID：system / http（StepFun）/ realtime（OpenAI）
        var engineID: String
        var voiceID: String
    }

    /// 各语言的默认语音，键是 Language 的 rawValue
    var voices: [String: Voice]?
    /// 初始的 StepFun 自定义音色候选
    var stepFunVoiceCandidates: [String]?
    /// 在设置中切换到 StepFun 时先选中的音色
    var stepFunDefaultVoiceID: String?
    /// 钥匙串里存 API key 用的服务名
    var keychainService: String?
    /// 不显示「AI 生成的内容可能有误」说明
    var hidesAIContentNotice: Bool?

    static let shared: LocalDefaults = {
        guard let url = Bundle.main.url(forResource: "LocalDefaults", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return LocalDefaults() }
        do {
            return try JSONDecoder().decode(LocalDefaults.self, from: data)
        } catch {
            assertionFailure("LocalDefaults.json 格式不对：\(error)")
            return LocalDefaults()
        }
    }()

    /// 模型、地址等取自 AppConfig，这里只决定引擎和音色
    func voiceProfile(for language: Language) -> VoiceProfile? {
        guard let voice = voices?[language.rawValue] else { return nil }
        return switch voice.engineID {
        case AppConfig.Speech.httpEngineID:
            VoiceProfile(engineID: voice.engineID, voiceID: voice.voiceID,
                         model: AppConfig.Speech.StepFun.model, baseURL: AppConfig.Speech.StepFun.baseURL)
        case AppConfig.Speech.realtimeEngineID:
            AppConfig.Speech.Realtime.profile(for: language, voiceID: voice.voiceID)
        default:
            VoiceProfile(engineID: AppConfig.Speech.systemEngineID, voiceID: voice.voiceID, model: nil, baseURL: nil)
        }
    }
}
