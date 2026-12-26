//
//  ReviewClozeTests.swift
//  原句挖空、卡片正面形式
//

import Testing
import Foundation
@testable import R_Flashcards

struct ReviewClozeTests {
    private let p = ReviewConfig.clozePlaceholder

    @Test func caseInsensitive() {
        #expect(Cloze.mask("Phase one is over.", forms: ["phase"]) == "\(p) one is over.")
        #expect(Cloze.mask("THE PHASE ENDS", forms: ["phase"]) == "THE \(p) ENDS")
    }

    @Test func variantsAreMasked() {
        #expect(Cloze.mask("Both phases went well.", forms: ["phase", "phases"]) == "Both \(p) went well.")
        #expect(Cloze.mask("She went home and goes again.", forms: ["go", "went", "goes"]) == "She \(p) home and \(p) again.")
    }

    @Test func segmentsMarkAnswers() {
        let segments = Cloze.segments("She went home and goes again.", forms: ["go", "went", "goes"])
        #expect(segments == [
            .init(text: "She ", isAnswer: false), .init(text: "went", isAnswer: true),
            .init(text: " home and ", isAnswer: false), .init(text: "goes", isAnswer: true),
            .init(text: " again.", isAnswer: false),
        ])
        #expect(Cloze.segments("Phase one", forms: ["phase"])?.first == .init(text: "Phase", isAnswer: true))
        #expect(Cloze.segments("The phaser fired.", forms: ["phase"]) == nil)
    }

    @Test func wholeWordOnly() {
        #expect(Cloze.mask("The phaser fired.", forms: ["phase"]) == nil)
        #expect(Cloze.mask("A rephase.", forms: ["phase"]) == nil)
        #expect(Cloze.mask("Phase-two begins.", forms: ["phase"]) == "\(p)-two begins.")
    }

    @Test func italianAccents() {
        #expect(Cloze.mask("Perché non vieni in città?", forms: ["città"]) == "Perché non vieni in \(p)?")
        #expect(Cloze.mask("PERCHÉ no?", forms: ["perché"]) == "\(p) no?")
        // 区分重音：e（和）≠ è（是）
        #expect(Cloze.mask("Lui è qui e lei no.", forms: ["è"]) == "Lui \(p) qui e lei no.")
        // 带重音的字母算词内字符：`città` 不会在 `cittàdina` 里被匹配
        #expect(Cloze.mask("cittàdina", forms: ["città"]) == nil)
    }

    @Test func decomposedAccentsMatch() {
        let decomposed = "citta\u{0300}"   // a + 组合重音符
        #expect(Cloze.mask("Vivo in \(decomposed).", forms: ["città"]) == "Vivo in \(p).")
        #expect(Cloze.mask("Vivo in città.", forms: [decomposed]) == "Vivo in \(p).")
    }

    @Test func apostrophes() {
        #expect(Cloze.mask("L'uomo è arrivato.", forms: ["uomo"]) == "L'\(p) è arrivato.")
        #expect(Cloze.mask("Il cappello dell’uomo.", forms: ["uomo"]) == "Il cappello dell’\(p).")
        #expect(Cloze.mask("The dog's bowl.", forms: ["dog"]) == "The \(p)'s bowl.")
        // 词形本身带撇号：直 / 弯撇号互相匹配
        #expect(Cloze.mask("Ho visto l’amica.", forms: ["l'amica"]) == "Ho visto \(p).")
    }

    @Test func multiWordForms() {
        #expect(Cloze.mask("Don't put  off the meeting.", forms: ["put off"]) == "Don't \(p) the meeting.")
    }

    @Test func noFormsOrNoMatch() {
        #expect(Cloze.mask("Anything", forms: []) == nil)
        #expect(Cloze.mask("Anything", forms: ["  "]) == nil)
        #expect(Cloze.mask("Nothing here.", forms: ["phase"]) == nil)
    }

    @Test func specialCharactersAreLiteral() {
        #expect(Cloze.mask("I like C++ a lot.", forms: ["C++"]) == "I like \(p) a lot.")
        #expect(Cloze.mask("phase", forms: ["phase"], placeholder: "$1\\") == "$1\\")
    }
}

@MainActor
struct ReviewFrontTests {
    private func entry(sentence: String?, variants: [String] = ["phases"]) -> Entry {
        let captures = sentence.map { [CaptureContext(sentence: $0, sourceType: .web)] } ?? []
        let e = Entry(language: .en, lemma: "phase", inputText: "phase", captures: captures, originDeviceID: "d")
        var content = Fixtures.content()
        content.morphology.variants = variants
        content.senses.append(.init(id: 2, definition: "a stage of the moon", glossZh: "月相", register: .neutral, frequency: .common, matchesCapture: true))
        e.content = content
        e.generationStatus = .ready
        return e
    }

    @Test func sentenceGivesClozeWithMatchingSenseHint() {
        let e = entry(sentence: "The moon's phases are pretty.")
        #expect(e.reviewFront == .cloze(masked: "The moon's \(ReviewConfig.clozePlaceholder) are pretty.", hint: "a stage of the moon"))
    }

    @Test func noSentenceGivesLemma() {
        #expect(entry(sentence: nil).reviewFront == .lemma)
        #expect(entry(sentence: "   ").reviewFront == .lemma)
    }

    @Test func unmatchedSentenceFallsBackToLemma() {
        #expect(entry(sentence: "Nothing to see.").reviewFront == .lemma)
    }
}
