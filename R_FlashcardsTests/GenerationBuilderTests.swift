//
//  GenerationBuilderTests.swift
//  GeneratedEntry → EntryContent 构建器与摘录截断
//

import Testing
import Foundation
@testable import R_Flashcards

struct GenerationBuilderTests {
    private let paravia = DictionaryExcerpt(dictionaryName: "Oxford Paravia", headword: "phase", text: "phase | feɪz | sample entry")

    private func build(_ g: GeneratedEntry, sentence: String? = nil, excerpts: [DictionaryExcerpt] = []) throws -> BuiltEntry {
        try EntryContentBuilder.build(from: g, contextSentence: sentence, excerpts: excerpts, generatedAt: GenSamples.date)
    }

    @Test func ipaSlashesAndWhitespaceAreStripped() throws {
        let c = try build(GenSamples.english()).content
        #expect(c.pronunciation.ipaUS == "feɪz")
        #expect(c.pronunciation.ipaUK == "feɪz")
        #expect(EntryContentBuilder.cleanIPA(" / ˈkamera / ") == "ˈkamera")
        #expect(EntryContentBuilder.cleanIPA("//") == nil)
        #expect(EntryContentBuilder.cleanIPA(nil) == nil)
    }

    @Test func noCaptureMeansNoMatchesCapture() throws {
        let c = try build(GenSamples.english(matchesCapture: true)).content
        #expect(c.senses.allSatisfy { !$0.matchesCapture })
        #expect(c.examples.allSatisfy { $0.source == .ai })
        #expect(c.senses.map(\.id) == [1, 2])
    }

    @Test func captureSentenceGoesFirstWithoutTranslation() throws {
        let c = try build(GenSamples.english(), sentence: "  We're in a new phase. ").content
        #expect(c.examples.first == .init(sentence: "We're in a new phase.", translationZh: nil, source: .capture))
        #expect(c.examples.count == 3)
        #expect(c.senses.first?.matchesCapture == true)
    }

    @Test func duplicatedCaptureSentenceIsRemovedAndTranslationReused() throws {
        var g = GenSamples.english()
        g.examples.insert(.init(sentence: "we're in a NEW phase", translationZh: "我们进入了新阶段。"), at: 1)
        let c = try build(g, sentence: "We're in a new phase.").content
        #expect(c.examples[0] == .init(sentence: "We're in a new phase.", translationZh: "我们进入了新阶段。", source: .capture))
        #expect(c.examples.filter { EntryContentBuilder.sentenceKey($0.sentence) == "we're in a new phase" }.count == 1)
    }

    @Test func matchingSenseIsMovedFirst() throws {
        var g = GenSamples.english(matchesCapture: false)
        g.senses[1].matchesCapture = true
        let c = try build(g, sentence: "The moon is in its first phase.").content
        #expect(c.senses.first?.glossZh == "月相")
        #expect(c.senses.map(\.id) == [1, 2])
    }

    @Test func pronunciationSourceIsDecidedByCode() throws {
        // 有摘录 + 模型声明来自词典 → dictionary，词典名取第一个摘录
        let a = try build(GenSamples.english(), excerpts: [paravia, .init(dictionaryName: "Other", headword: "x", text: "y")]).content
        #expect(a.pronunciation.source == .dictionary)
        #expect(a.pronunciation.dictionaryName == "Oxford Paravia")
        #expect(a.provenance.dictionaryGrounded)

        // 无摘录：即使模型声称来自词典也是 llm
        let b = try build(GenSamples.english()).content
        #expect(b.pronunciation.source == .llm)
        #expect(b.pronunciation.dictionaryName == nil)
        #expect(!b.provenance.dictionaryGrounded)

        // 有摘录但模型没有抄词典 → llm
        var g = GenSamples.english(); g.pronunciation.fromDictionary = false
        let c = try build(g, excerpts: [paravia]).content
        #expect(c.pronunciation.source == .llm)
        #expect(c.provenance.dictionaryGrounded)
    }

    /// 模型声称来自词典，但摘录原文里没有这份音标 → 仍是 llm（未校验）
    @Test func claimedDictionarySourceNeedsEvidenceInExcerpts() throws {
        var g = GenSamples.english()
        g.pronunciation.ipaUS = "fæz"
        g.pronunciation.ipaUK = "fæz"
        let c = try build(g, excerpts: [paravia]).content
        #expect(c.pronunciation.source == .llm)
        #expect(c.pronunciation.dictionaryName == nil)
    }

    /// 只有一个音标抄自词典、另一个是模型自己给的 → 整份发音仍是 llm，不能把编出来的那一半标成已校验
    @Test func everyIPAMustAppearInExcerpts() throws {
        var g = GenSamples.english()
        g.pronunciation.ipaUK = "fæz"
        let c = try build(g, excerpts: [paravia]).content
        #expect(c.pronunciation.source == .llm)
        #expect(c.pronunciation.dictionaryName == nil)

        // 两个音标分别出现在不同摘录里：都有依据，算 dictionary
        let us = DictionaryExcerpt(dictionaryName: "US", headword: "tomato", text: "tomato | təˈmeɪdoʊ | sample entry")
        let uk = DictionaryExcerpt(dictionaryName: "UK", headword: "tomato", text: "tomato | təˈmɑːtəʊ | sample entry")
        let p = EntryContent.Pronunciation(ipaUS: "təˈmeɪdoʊ", ipaUK: "təˈmɑːtəʊ", syllabification: nil, source: .llm, dictionaryName: nil)
        #expect(EntryContentBuilder.dictionaryEvidence(for: p, in: [us, uk])?.dictionaryName == "US")
        #expect(EntryContentBuilder.dictionaryEvidence(for: p, in: [us]) == nil)
    }

    /// 词典名取音标实际出现的那条摘录，而不是第一条
    @Test func dictionaryNameComesFromMatchingExcerpt() throws {
        let other = DictionaryExcerpt(dictionaryName: "Other", headword: "phase", text: "phase, sample entry without pronunciation")
        let c = try build(GenSamples.english(), excerpts: [other, paravia]).content
        #expect(c.pronunciation.source == .dictionary)
        #expect(c.pronunciation.dictionaryName == "Oxford Paravia")
    }

    /// 摘录里的音节标注可能带下点 ṣ，音标可能带括号与重音记号（词条为自编，只模拟这种格式）
    @Test func evidenceIgnoresStressMarksDotsBelowAndParentheses() {
        let italiano = DictionaryExcerpt(dictionaryName: "Dizionario", headword: "sviluppo", text: "sviluppo (ṣvi·lùp·po) voce di prova")
        let syllables = EntryContent.Pronunciation(ipaUS: nil, ipaUK: nil, syllabification: "svi·lùp·po",
                                                   source: .llm, dictionaryName: nil)
        #expect(EntryContentBuilder.dictionaryEvidence(for: syllables, in: [italiano])?.dictionaryName == "Dizionario")
        // 重音位置不同不算命中
        var wrongStress = syllables
        wrongStress.syllabification = "svì·lup·po"
        #expect(EntryContentBuilder.dictionaryEvidence(for: wrongStress, in: [italiano]) == nil)

        let children = DictionaryExcerpt(dictionaryName: "Paravia", headword: "children", text: "children | ˈtʃɪldr(ə)n | sample form → child")
        let ipa = EntryContent.Pronunciation(ipaUS: "ˈtʃɪldrən", ipaUK: nil, syllabification: nil, source: .llm, dictionaryName: nil)
        #expect(EntryContentBuilder.dictionaryEvidence(for: ipa, in: [children]) != nil)
    }

    @Test func sensesAndExamplesAreTruncated() throws {
        var g = GenSamples.english(examples: 6)
        g.senses += g.senses + g.senses
        let c = try build(g).content
        #expect(c.senses.count == AppConfig.LLM.maxSenses)
        #expect(c.examples.count == AppConfig.LLM.maxExamples)
        let withCapture = try build(g, sentence: "Capture.").content
        #expect(withCapture.examples.count == AppConfig.LLM.maxExamples)
        #expect(withCapture.examples.first?.source == .capture)
    }

    @Test func profilesFollowLanguage() throws {
        let en = try build(GenSamples.english()).content
        #expect(en.english != nil)
        #expect(en.italian == nil)
        let it = try build(GenSamples.italian())
        #expect(it.language == .it)
        #expect(it.content.english == nil)
        #expect(it.content.italian?.gender == .feminine)
        #expect(it.content.italian?.verbNotes == nil)
        #expect(it.content.pronunciation.syllabification == "cà·me·ra")
        try it.content.validate(language: .it)
    }

    @Test func provenanceAndMorphology() throws {
        let built = try build(GenSamples.english(lemma: "  phase "))
        #expect(built.lemma == "phase")
        let p = built.content.provenance
        #expect(p.provider == "deepseek")
        #expect(p.model == "deepseek-flash")
        #expect(p.promptVersion == AppConfig.LLM.promptVersion)
        #expect(p.generatedAt == GenSamples.date)
        #expect(built.content.morphology.variants == ["phases"])
    }

    @Test func emptyLemmaThrows() {
        #expect(throws: GenerationBuildError.emptyLemma) { try build(GenSamples.english(lemma: "  ")) }
    }

    @Test func excerptsAreTruncatedToTotalLimit() {
        let excerpts = (0..<5).map { DictionaryExcerpt(dictionaryName: "D\($0)", headword: "w", text: String(repeating: "a", count: 1_000)) }
        let t = GenerationPipeline.truncate(excerpts, perExcerpt: 800, total: 2_000)
        #expect(t.map(\.text.count) == [800, 800, 400])
        #expect(t.map(\.dictionaryName) == ["D0", "D1", "D2"])
        #expect(GenerationPipeline.truncate([.init(dictionaryName: nil, headword: "w", text: "  ")]).isEmpty)
    }
}
