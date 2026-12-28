//
//  EntryContent.swift
//  R-Flashcards
//
//  词条内容 + 校验 + 锁定字段组合并
//

import Foundation

nonisolated struct CaptureContext: Codable, Hashable, Sendable {
    var sentence: String?
    var sourceType: SourceType
    var sourceTitle: String?
    var sourceURL: String?
    var capturedAt: Date

    init(sentence: String? = nil, sourceType: SourceType, sourceTitle: String? = nil, sourceURL: String? = nil, capturedAt: Date = .now) {
        self.sentence = sentence
        self.sourceType = sourceType
        self.sourceTitle = sourceTitle
        self.sourceURL = sourceURL
        self.capturedAt = capturedAt
    }
}

nonisolated struct EntryContent: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    struct Sense: Codable, Sendable, Equatable {
        var id: Int
        var definition: String          // 目标语言释义
        var glossZh: String             // 一行中文简释
        var register: SenseRegister
        var frequency: SenseFrequency
        var matchesCapture: Bool
    }

    struct Example: Codable, Sendable, Equatable {
        var sentence: String
        var translationZh: String?
        var source: ExampleSource
    }

    struct Pronunciation: Codable, Sendable, Equatable {
        var ipaUS: String?
        var ipaUK: String?
        var syllabification: String?
        var source: PronunciationSource
        var dictionaryName: String?
    }

    struct EnglishProfile: Codable, Sendable, Equatable {
        var isPhrasalVerb: Bool
        var baseVerb: String
        var particle: String
    }

    struct ItalianProfile: Codable, Sendable, Equatable {
        var gender: GrammaticalGender?
        var number: GrammaticalNumber?
        var pluralForm: String?
        var verbNotes: String?
    }

    struct Morphology: Codable, Sendable, Equatable {
        var variants: [String]
        var notes: String
    }

    struct Provenance: Codable, Sendable, Equatable {
        var provider: String
        var model: String
        var promptVersion: Int
        var generatedAt: Date
        var dictionaryGrounded: Bool
    }

    var schemaVersion: Int = EntryContent.currentSchemaVersion
    var pos: PartOfSpeech
    var senses: [Sense]
    var examples: [Example]
    var pronunciation: Pronunciation
    var english: EnglishProfile?
    var italian: ItalianProfile?
    var morphology: Morphology
    var provenance: Provenance
}

// MARK: - 校验

nonisolated enum ContentValidationError: Error, Equatable, Sendable, CustomStringConvertible {
    case noSenses
    case emptySense(index: Int)
    case noExamples
    case emptyExample(index: Int)
    case missingEnglishIPA
    case missingItalianGender
    case missingPhrasalVerbParts
    case missingProvenance

    var description: String {
        switch self {
        case .noSenses: String(localized: "Definition missing")
        case .emptySense(let i): String(localized: "Definition \(i + 1) is empty")
        case .noExamples: String(localized: "Example missing")
        case .emptyExample(let i): String(localized: "Example \(i + 1) is empty")
        case .missingEnglishIPA: String(localized: "English pronunciation missing (US / UK)")
        case .missingItalianGender: String(localized: "Gender missing for an Italian noun")
        case .missingPhrasalVerbParts: String(localized: "Base verb or particle missing for a phrasal verb")
        case .missingProvenance: String(localized: "Generation source missing")
        }
    }
}

nonisolated extension EntryContent {
    func validate(language: Language) throws(ContentValidationError) {
        if senses.isEmpty { throw .noSenses }
        for (i, s) in senses.enumerated() where s.definition.isBlank || s.glossZh.isBlank {
            throw .emptySense(index: i)
        }
        if examples.isEmpty { throw .noExamples }
        for (i, e) in examples.enumerated() where e.sentence.isBlank {
            throw .emptyExample(index: i)
        }
        switch language {
        case .en:
            if pronunciation.ipaUS.isBlankOrNil && pronunciation.ipaUK.isBlankOrNil { throw .missingEnglishIPA }
            if let english, english.isPhrasalVerb, english.baseVerb.isBlank || english.particle.isBlank {
                throw .missingPhrasalVerbParts
            }
        case .it:
            if pos == .noun && italian?.gender == nil { throw .missingItalianGender }
        }
        if provenance.provider.isBlank || provenance.model.isBlank { throw .missingProvenance }
    }

    /// 用 `replacement` 替换本内容，但保留 `locked` 中的字段组。
    /// 返回值仍需由调用方 `validate` 后再一次性写入。
    func replacing(with replacement: EntryContent, preserving locked: Set<ContentFieldGroup>) -> EntryContent {
        var result = replacement
        if locked.contains(.senses) { result.senses = senses }
        if locked.contains(.examples) { result.examples = examples }
        if locked.contains(.pronunciation) { result.pronunciation = pronunciation }
        if locked.contains(.pos) { result.pos = pos }
        if locked.contains(.profile) { result.english = english; result.italian = italian }
        if locked.contains(.morphology) { result.morphology = morphology }
        return result
    }
}

nonisolated extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

nonisolated extension Optional where Wrapped == String {
    var isBlankOrNil: Bool { self?.isBlank ?? true }
}
