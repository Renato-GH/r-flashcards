//
//  DictionaryEnrichmentTests.swift
//  R-Flashcards
//
//  词典补正（假 LLM / 假词典 / 假同步）
//

#if os(macOS)
import Foundation
import SwiftData
import Testing
@testable import R_Flashcards

nonisolated private struct FakeDictionary: DictionaryLookup {
    var excerpts: [DictionaryExcerpt]
    func lookup(_ term: String) -> [DictionaryExcerpt] { excerpts }
}

/// 按提供方 id 返回结果或抛错；记录调用顺序
nonisolated private final class FakeLLM: LLMClient, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [String: Result<GeneratedEntry, LLMError>]
    private var _calls: [(GenerationRequest, String)] = []

    init(_ responses: [String: Result<GeneratedEntry, LLMError>]) { self.responses = responses }

    var calls: [(GenerationRequest, String)] { lock.withLock { _calls } }

    func generate(_ request: GenerationRequest, provider: LLMProviderConfig) async throws -> GeneratedEntry {
        let response = lock.withLock { () -> Result<GeneratedEntry, LLMError>? in
            _calls.append((request, provider.id))
            return responses[provider.id]
        }
        guard let response else { throw LLMError.noProviderAvailable }
        return try response.get()
    }
}

private final class FakeSync: SyncEngine {
    var events: [SyncEvent] = []
    var folderStatus: SyncFolderStatus { .notConfigured }
    var lastSyncAt: Date? { nil }
    func chooseFolder(_ url: URL) throws {}
    func emit(_ event: SyncEvent) { events.append(event) }
    func syncNow() async {}
    func audioDirectory() -> URL? { nil }
    func exportJSON() throws -> Data { Data() }
    func importJSON(_ data: Data) throws -> ImportSummary { ImportSummary(entries: 0, reviewLogs: 0) }
}

private let paravia = "Oxford Paravia Il Dizionario inglese - italiano/italiano - inglese"
private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

private let italianExcerpts = [DictionaryExcerpt(dictionaryName: "Dizionario italiano", headword: "sviluppo",
                                                  text: "sviluppo (ṣvi·lùp·po) voce di prova")]

private func generated(language: Language = .en, lemma: String? = nil, pos: PartOfSpeech = .noun, ipaUS: String? = "/feɪz/", ipaUK: String? = " /feɪz/ ",
                       syllabification: String? = nil, fromDictionary: Bool = true,
                       italian: GeneratedEntry.Italian? = nil) -> GeneratedEntry {
    GeneratedEntry(
        language: language, lemma: lemma ?? (language == .en ? "phase" : "sviluppo"), pos: pos,
        senses: [.init(definition: "LLM definition", glossZh: "模型释义", register: .formal, frequency: .rare, matchesCapture: true)],
        examples: [.init(sentence: "LLM example.", translationZh: nil)],
        pronunciation: .init(ipaUS: ipaUS, ipaUK: ipaUK, syllabification: syllabification, fromDictionary: fromDictionary),
        english: .init(isPhrasalVerb: true, baseVerb: "x", particle: "y"),
        italian: italian,
        morphology: .init(variants: ["llm"], notes: "llm"),
        providerID: "deepseek", model: "deepseek-flash")
}

@MainActor
private struct Harness {
    let container = Fixtures.container()
    let defaults: UserDefaults
    let settings: AppSettings

    init() {
        defaults = UserDefaults(suiteName: "tests.dict.\(UUID().uuidString)")!
        settings = AppSettings(defaults: defaults)
    }
    let sync = FakeSync()
    var context: ModelContext { container.mainContext }

    func service(llm: FakeLLM, excerpts: [DictionaryExcerpt] = [DictionaryExcerpt(dictionaryName: paravia, headword: "phase", text: "phase | feɪz | sample entry")]) -> DictionaryEnrichmentService {
        settings.providers = Fixtures.deepseekFirstProviders
        return DictionaryEnrichmentService(context: context, settings: settings, llm: llm, dictionary: FakeDictionary(excerpts: excerpts),
                                    sync: { [sync] in sync }, now: { fixedNow }, defaults: defaults)
    }

    /// 发音未校验（llm）的 ready 条目
    @discardableResult
    func insert(language: Language = .en, pos: PartOfSpeech = .noun, locked: Set<ContentFieldGroup> = [],
                status: GenerationStatus = .ready, source: PronunciationSource = .llm) throws -> Entry {
        var content = Fixtures.content(language: language, pos: pos)
        content.pronunciation.source = source
        content.pronunciation.dictionaryName = nil
        content.pronunciation.ipaUS = language == .en ? "fejs" : nil
        content.pronunciation.ipaUK = language == .en ? "fejs" : nil
        content.pronunciation.syllabification = language == .it ? "svilupo" : nil
        if language == .it { content.italian = .init(gender: .feminine, number: .plural, pluralForm: nil, verbNotes: "keep") }
        let entry = Entry(language: language, lemma: language == .en ? "phase" : "sviluppo", inputText: "phase",
                          originDeviceID: settings.deviceID, createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        entry.content = content
        entry.generationStatus = status
        entry.lockedFields = locked
        context.insert(entry)
        try context.save()
        return entry
    }
}

@MainActor
struct DictionaryEnrichmentTests {
    @Test func replacesOnlyAllowedFieldsAndEmitsUpsert() async throws {
        let h = Harness()
        let entry = try h.insert(pos: .verb)
        let before = try #require(entry.content)
        let llm = FakeLLM(["deepseek": .success(generated(pos: .noun))])

        await h.service(llm: llm).enrichUnverified()

        let after = try #require(entry.content)
        #expect(after.pronunciation == .init(ipaUS: "feɪz", ipaUK: "feɪz", syllabification: nil, source: .dictionary, dictionaryName: paravia))
        #expect(after.pos == .noun)
        #expect(after.senses == before.senses)
        #expect(after.examples == before.examples)
        #expect(after.english == before.english)
        #expect(after.morphology == before.morphology)
        var grounded = before.provenance
        grounded.dictionaryGrounded = true
        #expect(after.provenance == grounded)
        #expect(entry.updatedAt == fixedNow)
        #expect(h.sync.events == [.entryUpsert(entry.snapshot())])

        let (request, provider) = try #require(llm.calls.first)
        #expect(provider == "deepseek")
        #expect(request.mode == .enrichPronunciation)
        #expect(request.languageHint == .en)
        #expect(request.inputText == "phase")
        #expect(!request.dictionaryExcerpts.isEmpty)
    }

    @Test func italianProfileFieldsReplacedButVerbNotesKept() async throws {
        let h = Harness()
        let entry = try h.insert(language: .it)
        let italian = GeneratedEntry.Italian(gender: .masculine, number: .singular, pluralForm: " sviluppi ", verbNotes: "llm notes")
        let llm = FakeLLM(["deepseek": .success(generated(language: .it, ipaUS: nil, ipaUK: nil,
                                                          syllabification: "svi·lùp·po", italian: italian))])

        await h.service(llm: llm, excerpts: italianExcerpts).enrichUnverified()

        let after = try #require(entry.content)
        #expect(after.pronunciation.syllabification == "svi·lùp·po")
        #expect(after.pronunciation.source == .dictionary)
        #expect(after.italian == .init(gender: .masculine, number: .singular, pluralForm: "sviluppi", verbNotes: "keep"))
    }

    @Test func lockedPronunciationIsNotTouched() async throws {
        let h = Harness()
        let entry = try h.insert(locked: [.pronunciation])
        let before = entry.content
        let llm = FakeLLM(["deepseek": .success(generated())])
        await h.service(llm: llm).enrichUnverified()
        #expect(entry.content == before)
        #expect(llm.calls.isEmpty)
        #expect(h.sync.events.isEmpty)
    }

    @Test func lockedPosAndProfileArePreserved() async throws {
        let h = Harness()
        let entry = try h.insert(language: .it, pos: .noun, locked: [.pos, .profile])
        let before = try #require(entry.content)
        let italian = GeneratedEntry.Italian(gender: .masculine, number: .singular, pluralForm: "sviluppi", verbNotes: nil)
        let llm = FakeLLM(["deepseek": .success(generated(language: .it, pos: .verb, ipaUS: nil, ipaUK: nil,
                                                          syllabification: "svi·lùp·po", italian: italian))])

        await h.service(llm: llm, excerpts: italianExcerpts).enrichUnverified()

        let after = try #require(entry.content)
        #expect(after.pronunciation.syllabification == "svi·lùp·po")
        #expect(after.pos == before.pos)
        #expect(after.italian == before.italian)
        #expect(h.sync.events.count == 1)
    }

    @Test func noExcerptsKeepsLLMPronunciation() async throws {
        let h = Harness()
        let entry = try h.insert()
        let before = entry.content
        let llm = FakeLLM(["deepseek": .success(generated())])
        await h.service(llm: llm, excerpts: []).enrichUnverified()
        #expect(entry.content == before)
        #expect(llm.calls.isEmpty)
        #expect(h.sync.events.isEmpty)
    }

    @Test func fallsBackToSecondaryProvider() async throws {
        let h = Harness()
        let entry = try h.insert()
        let llm = FakeLLM(["deepseek": .failure(.timeout), "openai": .success(generated())])
        await h.service(llm: llm).enrichUnverified()
        #expect(llm.calls.map(\.1) == ["deepseek", "openai"])
        #expect(entry.content?.pronunciation.source == .dictionary)
        #expect(h.sync.events.count == 1)
    }

    @Test func allProvidersFailingKeepsContent() async throws {
        let h = Harness()
        let entry = try h.insert()
        let before = entry.content
        let updatedAt = entry.updatedAt
        let llm = FakeLLM(["deepseek": .failure(.timeout), "openai": .failure(.http(status: 500, body: ""))])
        await h.service(llm: llm).enrichUnverified()
        #expect(entry.content == before)
        #expect(entry.updatedAt == updatedAt)
        #expect(h.sync.events.isEmpty)
    }

    @Test func validationFailureKeepsContent() async throws {
        let h = Harness()
        let entry = try h.insert()
        let before = entry.content
        // 英语缺少 US / UK 音标 → 校验失败
        let llm = FakeLLM(["deepseek": .success(generated(ipaUS: "//", ipaUK: nil))])
        await h.service(llm: llm).enrichUnverified()
        #expect(entry.content == before)
        #expect(h.sync.events.isEmpty)
    }

    @Test func notFromDictionaryKeepsContent() async throws {
        let h = Harness()
        let entry = try h.insert()
        let before = entry.content
        let llm = FakeLLM(["deepseek": .success(generated(fromDictionary: false))])
        await h.service(llm: llm).enrichUnverified()
        #expect(entry.content == before)
        #expect(h.sync.events.isEmpty)
    }

    @Test func languageMismatchKeepsContent() async throws {
        let h = Harness()
        let entry = try h.insert()
        let before = entry.content
        let llm = FakeLLM(["deepseek": .success(generated(language: .it, syllabification: "fa"))])
        await h.service(llm: llm).enrichUnverified()
        #expect(entry.content == before)
    }

    @Test func skipsNonReadyAndVerifiedEntries() async throws {
        let h = Harness()
        try h.insert(status: .failed)
        try h.insert(source: .dictionary)
        let llm = FakeLLM(["deepseek": .success(generated())])
        await h.service(llm: llm).enrichUnverified()
        #expect(llm.calls.isEmpty)
    }

    @Test func failedAttemptIsNotRetriedUntilEntryChanges() async throws {
        let h = Harness()
        let entry = try h.insert()
        let llm = FakeLLM(["deepseek": .success(generated(fromDictionary: false))])
        let service = h.service(llm: llm)
        await service.enrichUnverified()
        await service.enrichUnverified()
        #expect(llm.calls.count == 1)
        entry.updatedAt = fixedNow
        await service.enrichUnverified()
        #expect(llm.calls.count == 2)
    }

    /// 模型声称来自词典，但摘录里根本没有这份音标：不算校验通过
    @Test func claimedButAbsentFromExcerptsKeepsLLM() async throws {
        let h = Harness()
        let entry = try h.insert()
        let before = entry.content
        let llm = FakeLLM(["deepseek": .success(generated(ipaUS: "fæz", ipaUK: "fæz"))])
        let service = h.service(llm: llm)
        await service.enrichUnverified()
        #expect(entry.content == before)
        #expect(h.sync.events.isEmpty)
    }

    /// 同形异义 / 跳转：模型返回了另一个词，不能把它的发音写进来
    @Test func differentLemmaKeepsContent() async throws {
        let h = Harness()
        let entry = try h.insert()
        let before = entry.content
        let llm = FakeLLM(["deepseek": .success(generated(lemma: "phrase"))])
        await h.service(llm: llm).enrichUnverified()
        #expect(entry.content == before)
    }

    @Test func dictionaryNameComesFromMatchingExcerpt() async throws {
        let h = Harness()
        let entry = try h.insert()
        let excerpts = [DictionaryExcerpt(dictionaryName: "Other", headword: "phase", text: "phase, sample entry without pronunciation"),
                        DictionaryExcerpt(dictionaryName: paravia, headword: "phase", text: "phase | feɪz | sample entry")]
        await h.service(llm: FakeLLM(["deepseek": .success(generated())]), excerpts: excerpts).enrichUnverified()
        #expect(entry.content?.pronunciation.dictionaryName == paravia)
        #expect(entry.content?.provenance.dictionaryGrounded == true)
    }

    /// 暂时性失败（网络 / 提供方）不记录结论，下次触发重试；确定的结论跨实例保留
    @Test func transientFailuresRetryButSettledResultsPersist() async throws {
        let h = Harness()
        try h.insert()
        let failing = FakeLLM(["deepseek": .failure(.timeout), "openai": .failure(.timeout)])
        let service = h.service(llm: failing)
        await service.enrichUnverified()
        await service.enrichUnverified()   // 退避期内：同一实例不再重试
        #expect(failing.calls.count == 2)
        await h.service(llm: failing).enrichUnverified()   // 失败不记结论：新实例（重启后）会再试
        #expect(failing.calls.count == 4)

        let negative = FakeLLM(["deepseek": .success(generated(fromDictionary: false))])
        await h.service(llm: negative).enrichUnverified()
        await h.service(llm: negative).enrichUnverified()   // 新实例（相当于重启）
        #expect(negative.calls.count == 1)
    }

    /// 已有结论的 updatedAt 跨实例要完全相等：这个值按 1970 基准往返会差一点，以前每次启动都会重查
    @Test func settledDateRoundTripsExactly() async throws {
        let h = Harness()
        let entry = try h.insert()
        entry.updatedAt = Date(timeIntervalSinceReferenceDate: 781_000_000.123456789)
        try h.context.save()
        let negative = FakeLLM(["deepseek": .success(generated(fromDictionary: false))])
        await h.service(llm: negative).enrichUnverified()
        await h.service(llm: negative).enrichUnverified()
        #expect(negative.calls.count == 1)
    }

    @Test func ipaSlashesStripped() {
        #expect(EntryContentBuilder.cleanIPA(" /ˈwɔmo/ ") == "ˈwɔmo")
        #expect(EntryContentBuilder.cleanIPA("/") == nil)
        #expect(EntryContentBuilder.cleanIPA(nil) == nil)
    }
}
#endif
