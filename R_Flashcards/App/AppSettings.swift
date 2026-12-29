//
//  AppSettings.swift
//  R-Flashcards
//
//  用户可改的设置（UserDefaults）。默认值来自 AppConfig。不含任何密钥。
//

import Foundation
import Observation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@Observable
final class AppSettings {
    /// 设置所用的 UserDefaults（测试中为独立 suite；同步引擎共用它保存 lastSyncAt）
    let defaults: UserDefaults

    private enum Key {
        static let deviceID = "deviceID"
        static let defaultLanguage = "defaultLanguage"
        static let providers = "llm.providers"
        static let voiceProfiles = "speech.voiceProfiles"
        static let voiceCandidates = "speech.stepfunVoiceCandidates"
        static let syncBookmark = "sync.folderBookmark"
        static let fontSize = "display.fontSize"
    }

    init(defaults: UserDefaults = .standard, local: LocalDefaults = .shared) {
        self.defaults = defaults
        defaultVoiceProfiles = AppConfig.Speech.defaultProfiles.merging(
            Language.allCases.compactMap { language in local.voiceProfile(for: language).map { (language, $0) } }
        ) { _, localProfile in localProfile }
        defaultStepFunVoiceID = local.stepFunDefaultVoiceID ?? AppConfig.Speech.StepFun.defaultVoiceID
        if let id = defaults.string(forKey: Key.deviceID) {
            deviceID = id
        } else {
            deviceID = UUID().uuidString
            defaults.set(deviceID, forKey: Key.deviceID)
        }
        defaultLanguage = defaults.string(forKey: Key.defaultLanguage).flatMap(Language.init(rawValue:))
        // 之后新增的预设提供方追加在末尾（已保存的提供方保持用户的设置与顺序）
        let storedProviders = Self.decode([LLMProviderConfig].self, defaults.data(forKey: Key.providers)) ?? []
        let correctedProviders = Self.correctingMistypedModels(storedProviders)
        providers = correctedProviders + AppConfig.LLM.presets.filter { preset in !correctedProviders.contains { $0.id == preset.id } }
        if correctedProviders != storedProviders {
            defaults.set(Self.encode(correctedProviders), forKey: Key.providers)
        }
        let storedProfiles = Self.decode([Language: VoiceProfile].self, defaults.data(forKey: Key.voiceProfiles))
        let migratedProfiles = storedProfiles.map(Self.migratingRemovedOpenAITTS)
        voiceProfiles = migratedProfiles ?? defaultVoiceProfiles
        // init 中的赋值不触发 didSet，迁移结果在这里保存
        if let migratedProfiles, migratedProfiles != storedProfiles {
            defaults.set(Self.encode(migratedProfiles), forKey: Key.voiceProfiles)
        }
        stepFunVoiceCandidates = defaults.stringArray(forKey: Key.voiceCandidates) ?? local.stepFunVoiceCandidates ?? AppConfig.Speech.StepFun.candidateVoiceIDs
        syncFolderBookmark = defaults.data(forKey: Key.syncBookmark)
        let storedFontSize = defaults.object(forKey: Key.fontSize) as? Double
        fontSize = Self.clampedFontSize(storedFontSize ?? AppConfig.Display.defaultFontSize)
    }

    // MARK: 字号

    /// 界面基准字号（pt），始终在 AppConfig.Display.fontSizeRange 内
    var fontSize: Double {
        didSet {
            let clamped = Self.clampedFontSize(fontSize)
            if clamped != fontSize { fontSize = clamped }
            // 无论上面的再赋值是否再次触发 didSet，都保存钳制后的值
            defaults.set(clamped, forKey: Key.fontSize)
        }
    }

    var canIncreaseFontSize: Bool { fontSize < AppConfig.Display.maximumFontSize }
    var canDecreaseFontSize: Bool { fontSize > AppConfig.Display.minimumFontSize }

    func increaseFontSize() { fontSize += AppConfig.Display.fontSizeStep }
    func decreaseFontSize() { fontSize -= AppConfig.Display.fontSizeStep }
    func resetFontSize() { fontSize = AppConfig.Display.defaultFontSize }

    /// 限制在允许范围内并取整（手动输入的小数也按整数 pt 处理）
    nonisolated static func clampedFontSize(_ value: Double) -> Double {
        guard value.isFinite else { return AppConfig.Display.defaultFontSize }
        let range = AppConfig.Display.fontSizeRange
        return min(max(value.rounded(), range.lowerBound), range.upperBound)
    }

    /// 首次启动生成，存 UserDefaults，不跨设备
    let deviceID: String

    /// 只在无上下文且有歧义时作为提示
    var defaultLanguage: Language? {
        didSet { defaults.set(defaultLanguage?.rawValue, forKey: Key.defaultLanguage) }
    }

    /// 有序：第一个 enabled 的为主提供方，其后为备用
    var providers: [LLMProviderConfig] {
        didSet { defaults.set(Self.encode(providers), forKey: Key.providers) }
    }

    /// 没改过语音设置时用的配置：AppConfig 的默认值，LocalDefaults 里写了的优先
    @ObservationIgnored private let defaultVoiceProfiles: [Language: VoiceProfile]
    /// 切换到 StepFun 时先选中的音色
    @ObservationIgnored let defaultStepFunVoiceID: String

    var voiceProfiles: [Language: VoiceProfile] {
        didSet { defaults.set(Self.encode(voiceProfiles), forKey: Key.voiceProfiles) }
    }

    /// StepFun 自定义音色候选（可增删；套餐音色见 AppConfig.Speech.StepFun.presetVoiceIDs）
    var stepFunVoiceCandidates: [String] {
        didSet { defaults.set(stepFunVoiceCandidates, forKey: Key.voiceCandidates) }
    }

    /// 旧版预设把 Claude 的模型 ID 写成了 `claude-haiku-5.5`（正确写法用连字符），保存过的设置在这里更正
    private static func correctingMistypedModels(_ providers: [LLMProviderConfig]) -> [LLMProviderConfig] {
        providers.map { provider in
            var provider = provider
            if provider.model == "claude-haiku-5.5" { provider.model = "claude-haiku-5-5" }
            return provider
        }
    }

    /// 旧版的「OpenAI TTS」选项已移除（HTTP 引擎 + OpenAI 密钥账号）：改用 OpenAI Realtime，它支持的音色保留，其余用默认音色。
    /// StepFun 的配置不带 OpenAI 密钥账号，不受影响
    private static func migratingRemovedOpenAITTS(_ profiles: [Language: VoiceProfile]) -> [Language: VoiceProfile] {
        var result = profiles
        for (language, profile) in profiles
        where profile.engineID == AppConfig.Speech.httpEngineID && profile.keychainAccount == AppConfig.Speech.Realtime.keychainAccount {
            let voiceID = AppConfig.Speech.Realtime.voiceIDs.contains(profile.voiceID) ? profile.voiceID : AppConfig.Speech.Realtime.defaultVoiceID
            result[language] = AppConfig.Speech.Realtime.profile(for: language, voiceID: voiceID)
        }
        return result
    }

    /// 同步文件夹的安全作用域书签
    var syncFolderBookmark: Data? {
        didSet { defaults.set(syncFolderBookmark, forKey: Key.syncBookmark) }
    }

    var enabledProviders: [LLMProviderConfig] { providers.filter(\.enabled) }

    func voiceProfile(for language: Language) -> VoiceProfile {
        voiceProfiles[language] ?? defaultVoiceProfiles[language]!
    }

    /// 只取一次：`Host.current()` 可能做主机名解析，不适合在视图 body 中反复调用
    var deviceName: String { Self.currentDeviceName }

    private static let currentDeviceName: String = {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #else
        UIDevice.current.name
        #endif
    }()

    var platformName: String {
        #if os(macOS)
        "macOS"
        #else
        "iOS"
        #endif
    }

    private static func encode<T: Encodable>(_ value: T) -> Data? { try? JSONEncoder().encode(value) }
    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data?) -> T? {
        data.flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}
