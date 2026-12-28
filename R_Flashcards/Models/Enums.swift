//
//  Enums.swift
//  R-Flashcards
//
//  数据模型中的枚举。rawValue 即持久化 / 同步 / LLM schema 中的取值，不得改动。
//

import Foundation

nonisolated enum Language: String, Codable, CaseIterable, Sendable, Identifiable {
    case en, it
    var id: String { rawValue }
    /// 跟随界面语言的名称；`displayName` 是该语言自己的写法
    var localizedName: String {
        switch self {
        case .en: String(localized: "English")
        case .it: String(localized: "Italian")
        }
    }

    var displayName: String {
        switch self {
        case .en: "English"
        case .it: "Italiano"
        }
    }
    /// AVSpeech / BCP-47 语言代码
    var localeIdentifier: String {
        switch self {
        case .en: "en-US"
        case .it: "it-IT"
        }
    }
}

nonisolated enum GenerationStatus: String, Codable, Sendable {
    case pending, generating, ready, failed
}

nonisolated enum PronunciationSource: String, Codable, Sendable {
    case dictionary, llm
}

/// 复习反馈。只有三档。
nonisolated enum Rating: String, Codable, CaseIterable, Sendable {
    case again, hard, good
}

/// 用户手动编辑过的字段组；再生成与词典补正都不得覆盖
nonisolated enum ContentFieldGroup: String, Codable, CaseIterable, Sendable {
    case senses, examples, pronunciation, pos, profile, morphology
}

nonisolated enum SourceType: String, Codable, CaseIterable, Sendable {
    case manual, web, pdf, shareSheet, service, intent, realtimeInterpreter
}

nonisolated enum PartOfSpeech: String, Codable, CaseIterable, Sendable {
    case noun, verb, adj, adv, prep, conj, pron, det, interj, phrase, other
}

nonisolated enum SenseRegister: String, Codable, CaseIterable, Sendable {
    case neutral, formal, informal
}

nonisolated enum SenseFrequency: String, Codable, CaseIterable, Sendable {
    case common, uncommon, rare
}

nonisolated enum ExampleSource: String, Codable, Sendable {
    case ai, capture
}

nonisolated enum GrammaticalGender: String, Codable, CaseIterable, Sendable {
    case masculine, feminine
}

nonisolated enum GrammaticalNumber: String, Codable, CaseIterable, Sendable {
    case singular, plural
}

/// 慢放档位。数值是播放速率，变速不变调。
nonisolated enum PlaybackSpeed: Double, Codable, CaseIterable, Sendable {
    case half = 0.5
    case threeQuarters = 0.75
    case normal = 1.0
}
