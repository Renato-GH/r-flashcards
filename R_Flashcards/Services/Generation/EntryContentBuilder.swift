//
//  EntryContentBuilder.swift
//  R-Flashcards
//
//  GeneratedEntry → EntryContent（纯函数）。
//  只做结构整理与格式清理；不推导任何语言事实。
//

import Foundation

/// 构建结果：要一次性写入 Entry 的 lemma / language / content
nonisolated struct BuiltEntry: Sendable, Equatable {
    var language: Language
    var lemma: String
    var content: EntryContent
}

nonisolated enum GenerationBuildError: Error, Equatable, Sendable, CustomStringConvertible {
    case emptyLemma
    var description: String {
        switch self {
        case .emptyLemma: String(localized: "The model returned an empty lemma")
        }
    }
}

nonisolated enum EntryContentBuilder {
    static func build(
        from g: GeneratedEntry,
        contextSentence: String?,
        excerpts: [DictionaryExcerpt],
        generatedAt: Date
    ) throws(GenerationBuildError) -> BuiltEntry {
        let lemma = g.lemma.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lemma.isEmpty else { throw .emptyLemma }
        let capture = contextSentence?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCapture = !(capture ?? "").isEmpty

        // 义项：无原句时一律 matchesCapture = false；有原句时把匹配的义项稳定地排到前面，再截断
        var senses = g.senses.map { s in
            EntryContent.Sense(id: 0, definition: s.definition.trimmingCharacters(in: .whitespacesAndNewlines),
                               glossZh: s.glossZh.trimmingCharacters(in: .whitespacesAndNewlines),
                               register: s.register, frequency: s.frequency,
                               matchesCapture: hasCapture && s.matchesCapture)
        }
        if hasCapture {
            senses = senses.filter(\.matchesCapture) + senses.filter { !$0.matchesCapture }
        }
        senses = Array(senses.prefix(AppConfig.LLM.maxSenses))
        for i in senses.indices { senses[i].id = i + 1 }

        // 例句：原句置首（source = capture），模型例句中与原句重复的去掉（沿用其翻译）
        var examples: [EntryContent.Example] = []
        var aiExamples = g.examples
            .map { EntryContent.Example(sentence: $0.sentence.trimmingCharacters(in: .whitespacesAndNewlines),
                                        translationZh: $0.translationZh.flatMap(nonBlank), source: .ai) }
            .filter { !$0.sentence.isEmpty }
        if hasCapture, let capture {
            let key = sentenceKey(capture)
            let duplicate = aiExamples.first { sentenceKey($0.sentence) == key }
            aiExamples.removeAll { sentenceKey($0.sentence) == key }
            examples.append(.init(sentence: capture, translationZh: duplicate?.translationZh, source: .capture))
        }
        var seen = Set(examples.map { sentenceKey($0.sentence) })
        for e in aiExamples where seen.insert(sentenceKey(e.sentence)).inserted {
            examples.append(e)
        }
        examples = Array(examples.prefix(AppConfig.LLM.maxExamples))

        // 发音：来源由代码决定——模型声明抄自词典，且每个音标 / 音节标注都确实出现在摘录原文里 → dictionary
        var pronunciation = EntryContent.Pronunciation(
            ipaUS: cleanIPA(g.pronunciation.ipaUS),
            ipaUK: cleanIPA(g.pronunciation.ipaUK),
            syllabification: g.pronunciation.syllabification.flatMap(nonBlank),
            source: .llm,
            dictionaryName: nil
        )
        if g.pronunciation.fromDictionary, let evidence = dictionaryEvidence(for: pronunciation, in: excerpts) {
            pronunciation.source = .dictionary
            pronunciation.dictionaryName = evidence.dictionaryName
        }

        let english: EntryContent.EnglishProfile? = g.language == .en ? g.english.map {
            .init(isPhrasalVerb: $0.isPhrasalVerb,
                  baseVerb: $0.baseVerb.trimmingCharacters(in: .whitespacesAndNewlines),
                  particle: $0.particle.trimmingCharacters(in: .whitespacesAndNewlines))
        } : nil
        let italian: EntryContent.ItalianProfile? = g.language == .it ? g.italian.map {
            .init(gender: $0.gender, number: $0.number,
                  pluralForm: $0.pluralForm.flatMap(nonBlank), verbNotes: $0.verbNotes.flatMap(nonBlank))
        } : nil

        var variantSeen = Set<String>()
        let variants = g.morphology.variants
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && variantSeen.insert($0.lowercased()).inserted }

        let content = EntryContent(
            pos: g.pos,
            senses: senses,
            examples: examples,
            pronunciation: pronunciation,
            english: english,
            italian: italian,
            morphology: .init(variants: variants, notes: g.morphology.notes.trimmingCharacters(in: .whitespacesAndNewlines)),
            provenance: .init(provider: g.providerID, model: g.model, promptVersion: AppConfig.LLM.promptVersion,
                              generatedAt: generatedAt, dictionaryGrounded: !excerpts.isEmpty)
        )
        return BuiltEntry(language: g.language, lemma: lemma, content: content)
    }

    /// 这份发音的词典依据：每个音标（以及带音节分隔符的音节标注）都要在某条摘录原文里找得到，
    /// 否则返回 nil——不能因为一半抄自词典，就把模型自己给的另一半也标成已校验。
    /// 返回含有全部候选的摘录，没有则返回含有任一候选的第一条（用于 dictionaryName）。
    /// 只做字符串包含检查，不从拼写推导任何东西；比较前忽略重音记号 ˈˌ、`/`、括号、空白，
    /// 以及意大利语词典标注浊音 s / z 的下点（ṣ ẓ），音节分隔符统一为 `·`。
    static func dictionaryEvidence(for p: EntryContent.Pronunciation, in excerpts: [DictionaryExcerpt]) -> DictionaryExcerpt? {
        // 音节标注要带分隔符才算：不带分隔符的音节标注就是拼写本身，必然出现在词目里
        let syllables = p.syllabification.map(evidenceForm).flatMap { $0.contains("·") ? $0 : nil }
        let candidates = ([p.ipaUS, p.ipaUK].compactMap { $0 }.map(evidenceForm) + [syllables].compactMap { $0 })
            .filter { $0.count >= 2 }
        guard !candidates.isEmpty else { return nil }
        let texts = excerpts.map { evidenceForm($0.text) }
        guard candidates.allSatisfy({ c in texts.contains { $0.contains(c) } }) else { return nil }
        let index = texts.firstIndex { t in candidates.allSatisfy { t.contains($0) } }
            ?? texts.firstIndex { t in candidates.contains { t.contains($0) } }
        return index.map { excerpts[$0] }
    }

    private static func evidenceForm(_ s: String) -> String {
        let ignored: Set<Character> = ["ˈ", "ˌ", "'", "/", "[", "]", "(", ")"]
        let separators: Set<Character> = ["-", "‧", "•"]
        let decomposed = s.decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0 != "\u{0323}" }
        let chars = String(String.UnicodeScalarView(decomposed)).precomposedStringWithCanonicalMapping
            .filter { !$0.isWhitespace && !ignored.contains($0) }
        return String(chars.map { separators.contains($0) ? "·" : $0 })
    }

    /// 去掉 IPA 首尾的 `/` 与空白（模型有时返回 `/feɪz/`）；空串 → nil
    static func cleanIPA(_ ipa: String?) -> String? {
        guard let ipa else { return nil }
        let cleaned = ipa.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/")))
        return cleaned.isEmpty ? nil : cleaned
    }

    /// 例句去重用的键：不区分大小写与变音符号，忽略首尾标点与多余空白
    static func sentenceKey(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func nonBlank(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
