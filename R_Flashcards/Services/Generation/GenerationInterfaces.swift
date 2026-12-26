//
//  GenerationInterfaces.swift
//  R-Flashcards
//
//  生成服务接口。
//

import Foundation

nonisolated struct LLMProviderConfig: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var displayName: String
    var baseURL: URL
    var model: String
    /// Responses API `reasoning.effort`；nil 表示不发送该字段
    var reasoningEffort: String?
    var keychainAccount: String
    var enabled: Bool
}

nonisolated struct GenerationRequest: Sendable, Equatable {
    enum Mode: String, Sendable, Equatable {
        /// 生成完整词条
        case full
        /// 词典补正：只抽取发音、词性、阴阳性、复数
        case enrichPronunciation
    }

    var inputText: String
    var contextSentence: String?
    var languageHint: Language?
    var dictionaryExcerpts: [DictionaryExcerpt]   // iOS 上为空
    var mode: Mode
}

/// LLM 按 JSON Schema 返回的结构（字段名与 schema 一致）
nonisolated struct GeneratedEntry: Codable, Sendable, Equatable {
    struct Sense: Codable, Sendable, Equatable {
        var definition: String
        var glossZh: String
        var register: SenseRegister
        var frequency: SenseFrequency
        var matchesCapture: Bool
    }
    struct Example: Codable, Sendable, Equatable {
        var sentence: String
        var translationZh: String?
    }
    struct Pronunciation: Codable, Sendable, Equatable {
        var ipaUS: String?
        var ipaUK: String?
        var syllabification: String?
        var fromDictionary: Bool
    }
    struct English: Codable, Sendable, Equatable {
        var isPhrasalVerb: Bool
        var baseVerb: String
        var particle: String
    }
    struct Italian: Codable, Sendable, Equatable {
        var gender: GrammaticalGender?
        var number: GrammaticalNumber?
        var pluralForm: String?
        var verbNotes: String?
    }
    struct Morphology: Codable, Sendable, Equatable {
        var variants: [String]
        var notes: String
    }

    var language: Language
    var lemma: String
    var pos: PartOfSpeech
    var senses: [Sense]
    var examples: [Example]
    var pronunciation: Pronunciation
    var english: English?
    var italian: Italian?
    var morphology: Morphology

    /// 实际产生结果的提供方与模型（由 LLMClient 填写，不来自模型输出）
    var providerID: String = ""
    var model: String = ""

    private enum CodingKeys: String, CodingKey {
        case language, lemma, pos, senses, examples, pronunciation, english, italian, morphology
    }
}

nonisolated enum LLMError: Error, Sendable, Equatable {
    case missingAPIKey(provider: String)
    /// 钥匙串暂时不可用（被锁定、需要授权等），不是「没有设置」
    case keychainUnavailable(String)
    case network(String)
    case http(status: Int, body: String)
    case timeout
    case invalidResponse(String)
    case noProviderAvailable
}

nonisolated protocol LLMClient: Sendable {
    func generate(_ request: GenerationRequest, provider: LLMProviderConfig) async throws -> GeneratedEntry
}

@MainActor protocol GenerationQueue: AnyObject {
    /// 新条目入队（只处理 originDeviceID == 本机 的条目）
    func enqueue(_ entryID: UUID)
    /// 手动重试失败条目
    func retry(_ entryID: UUID)
    /// 重新生成已就绪条目（原子替换，尊重 lockedFields）
    func regenerate(_ entryID: UUID)
    /// 启动时恢复上次中断的 pending / generating 条目，并为还有次数的失败条目重新排期自动重试
    func resumePending()
}
