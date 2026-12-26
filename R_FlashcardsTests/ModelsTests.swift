//
//  ModelsTests.swift
//  数据模型、校验、锁定字段、快照往返
//

import Testing
import Foundation
import SwiftData
@testable import R_Flashcards

enum Fixtures {
    static func content(language: Language = .en, pos: PartOfSpeech = .noun) -> EntryContent {
        EntryContent(
            pos: pos,
            senses: [.init(id: 1, definition: "a distinct period", glossZh: "阶段", register: .neutral, frequency: .common, matchesCapture: false)],
            examples: [.init(sentence: "We're in the early phase.", translationZh: "我们处于早期阶段。", source: .ai)],
            pronunciation: language == .en
                ? .init(ipaUS: "feɪz", ipaUK: "feɪz", syllabification: nil, source: .dictionary, dictionaryName: "Paravia")
                : .init(ipaUS: nil, ipaUK: nil, syllabification: "ṣvi·lùp·po", source: .dictionary, dictionaryName: "Dizionario"),
            english: language == .en ? .init(isPhrasalVerb: false, baseVerb: "", particle: "") : nil,
            italian: language == .it ? .init(gender: .masculine, number: .singular, pluralForm: "sviluppi", verbNotes: nil) : nil,
            morphology: .init(variants: ["phases"], notes: ""),
            provenance: .init(provider: "deepseek", model: "deepseek-flash", promptVersion: 1, generatedAt: Date(timeIntervalSince1970: 1_790_000_000), dictionaryGrounded: true)
        )
    }

    @MainActor static func container() -> ModelContainer { AppServices.makeContainer(inMemory: true) }

    /// 固定的「deepseek 主、openai 备」顺序：主备切换测试只关心机制，不依赖 AppConfig 的默认顺序
    static var deepseekFirstProviders: [LLMProviderConfig] {
        let ids = ["deepseek", "openai", "anthropic"]
        return AppConfig.LLM.presets.sorted { (ids.firstIndex(of: $0.id) ?? 99) < (ids.firstIndex(of: $1.id) ?? 99) }
    }
}

struct EntryContentValidationTests {
    @Test func validEnglishPasses() throws {
        try Fixtures.content().validate(language: .en)
    }

    @Test func validItalianPasses() throws {
        try Fixtures.content(language: .it).validate(language: .it)
    }

    @Test func missingSensesFails() {
        var c = Fixtures.content(); c.senses = []
        #expect(throws: ContentValidationError.noSenses) { try c.validate(language: .en) }
    }

    @Test func blankGlossFails() {
        var c = Fixtures.content(); c.senses[0].glossZh = "  "
        #expect(throws: ContentValidationError.emptySense(index: 0)) { try c.validate(language: .en) }
    }

    @Test func missingExamplesFails() {
        var c = Fixtures.content(); c.examples = []
        #expect(throws: ContentValidationError.noExamples) { try c.validate(language: .en) }
    }

    @Test func englishNeedsOneIPA() throws {
        var c = Fixtures.content(); c.pronunciation.ipaUS = nil; c.pronunciation.ipaUK = ""
        #expect(throws: ContentValidationError.missingEnglishIPA) { try c.validate(language: .en) }
        c.pronunciation.ipaUK = "feɪz"
        try c.validate(language: .en)
    }

    @Test func italianNeedsNoIPA() throws {
        var c = Fixtures.content(language: .it); c.pronunciation.syllabification = nil
        try c.validate(language: .it)
    }

    @Test func italianNounNeedsGender() throws {
        var c = Fixtures.content(language: .it); c.italian?.gender = nil
        #expect(throws: ContentValidationError.missingItalianGender) { try c.validate(language: .it) }
        c.pos = .adv
        try c.validate(language: .it)
    }

    @Test func phrasalVerbNeedsParts() {
        var c = Fixtures.content(pos: .verb); c.english = .init(isPhrasalVerb: true, baseVerb: "put", particle: "")
        #expect(throws: ContentValidationError.missingPhrasalVerbParts) { try c.validate(language: .en) }
    }

    @Test func provenanceRequired() {
        var c = Fixtures.content(); c.provenance.model = ""
        #expect(throws: ContentValidationError.missingProvenance) { try c.validate(language: .en) }
    }
}

struct LockedFieldsTests {
    @Test func replacingPreservesLockedGroups() {
        let old = Fixtures.content()
        var new = Fixtures.content()
        new.senses[0].definition = "new definition"
        new.examples[0].sentence = "New example."
        new.pronunciation.ipaUS = "fejz"
        new.pos = .verb
        new.morphology.variants = ["phased"]

        let merged = old.replacing(with: new, preserving: [.senses, .pronunciation])
        #expect(merged.senses == old.senses)
        #expect(merged.pronunciation == old.pronunciation)
        #expect(merged.examples == new.examples)
        #expect(merged.pos == .verb)
        #expect(merged.morphology == new.morphology)
    }

    @Test func profileGroupCoversBothProfiles() {
        let old = Fixtures.content(language: .it)
        var new = old; new.italian?.gender = .feminine
        #expect(old.replacing(with: new, preserving: [.profile]).italian?.gender == .masculine)
        #expect(old.replacing(with: new, preserving: []).italian?.gender == .feminine)
    }
}

@MainActor
struct EntryPersistenceTests {
    @Test func entryRoundTripsThroughSwiftData() throws {
        let container = Fixtures.container()
        let context = container.mainContext
        let capture = CaptureContext(sentence: "Ho prenotato una camera.", sourceType: .manual, capturedAt: Date(timeIntervalSince1970: 1_790_000_000))
        let entry = Entry(language: .it, lemma: "camera", inputText: "camera", captures: [capture], originDeviceID: "dev-a")
        entry.content = Fixtures.content(language: .it)
        entry.lockedFields = [.examples, .senses]
        entry.generationStatus = .ready
        context.insert(entry)
        try context.save()

        let ready = GenerationStatus.ready.rawValue
        let fetched = try context.fetch(FetchDescriptor<Entry>(predicate: #Predicate { $0.generationStatusRaw == ready }))
        #expect(fetched.count == 1)
        let e = try #require(fetched.first)
        #expect(e.language == .it)
        #expect(e.captures == [capture])
        #expect(e.content == Fixtures.content(language: .it))
        #expect(e.lockedFields == [.examples, .senses])
        #expect(e.latestCaptureSentence == "Ho prenotato una camera.")
        #expect(e.schedule == .new(at: e.createdAt))
    }

    @Test func snapshotRoundTripKeepsAllNonScheduleFields() throws {
        let entry = Entry(language: .en, lemma: "phase", inputText: "phases",
                          captures: [CaptureContext(sentence: nil, sourceType: .service, sourceTitle: "Safari", sourceURL: "https://example.com", capturedAt: Date(timeIntervalSince1970: 1_790_000_000.5))],
                          originDeviceID: "dev-a", createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        entry.content = Fixtures.content()
        entry.generationStatus = .ready
        entry.lockedFields = [.pos]
        let snap = entry.snapshot()

        let data = try JSONCoding.encoder.encode(snap)
        let decoded = try JSONCoding.decoder.decode(EntrySnapshot.self, from: data)
        #expect(decoded == snap)

        let copy = Entry(snapshot: decoded)
        #expect(copy.snapshot() == snap)
        #expect(copy.schedule == .new(at: snap.createdAt))
    }

    @Test func replayedScheduleIsApplied() {
        let entry = Entry(language: .en, lemma: "x", inputText: "x", originDeviceID: "d")
        let s = ScheduleState(due: .distantFuture, stability: 3.2, difficulty: 5.1, state: 2, learningSteps: 0, scheduledDays: 4, reps: 3, lapses: 1, lastReviewedAt: .now)
        entry.applyReplayedSchedule(s)
        #expect(entry.schedule == s)
    }
}

struct JSONCodingTests {
    /// 规整值必须是编码 / 解码的不动点（否则两台设备的 FSRS 重放会有毫秒差）
    @Test func wireNormalizedIsFixpointOfCoding() throws {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<2_000 {
            let raw = Date(timeIntervalSince1970: Double.random(in: 1_700_000_000...1_900_000_000, using: &generator))
            let normalized = raw.wireNormalized
            let decoded = try JSONCoding.decoder.decode([Date].self, from: JSONCoding.encoder.encode([raw]))[0]
            #expect(decoded == normalized)
            let again = try JSONCoding.decoder.decode([Date].self, from: JSONCoding.encoder.encode([decoded]))[0]
            #expect(again == decoded)
            #expect(normalized.wireNormalized == normalized)
        }
    }

    @Test func wireStringFormat() {
        #expect(Date(timeIntervalSince1970: 1_791_630_553.6675).wireString == "2026-10-10T11:09:13.668Z")
        #expect(Date(timeIntervalSince1970: 0.9996).wireString == "1970-01-01T00:00:01.000Z")
        #expect(Date(wireString: "2026-10-10T11:09:13Z") == Date(timeIntervalSince1970: 1_791_630_553))
    }

    @Test func datesKeepMillisecondPrecision() throws {
        let date = Date(timeIntervalSince1970: 1_790_000_000.123)
        let data = try JSONCoding.encoder.encode([date])
        let back = try JSONCoding.decoder.decode([Date].self, from: data)
        #expect(abs(back[0].timeIntervalSince(date)) < 0.001)
    }
}

/// 真实钥匙串读写（在沙盒宿主 App 内运行；回归 -34018 errSecMissingEntitlement）
struct KeychainStoreTests {
    @Test func writeReadUpdateDelete() throws {
        let store = KeychainStore()
        let account = "tests.\(UUID().uuidString)"
        defer { try? store.delete(account: account) }
        try store.write("value-1", account: account)
        #expect(try store.read(account: account) == "value-1")
        try store.write("value-2", account: account)
        #expect(try store.read(account: account) == "value-2")
        #expect(throws: KeychainError.emptyValue) { try store.write("  ", account: account) }
        #expect(try store.read(account: account) == "value-2")
        try store.delete(account: account)
        #expect(try store.read(account: account) == nil)
    }
}
