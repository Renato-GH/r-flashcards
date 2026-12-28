//
//  CaptureTests.swift
//  收词、去重、原句合并、事件、入队、Intent 文案
//

import Testing
import Foundation
import SwiftData
@testable import R_Flashcards

private final class FakeQueue: GenerationQueue {
    var enqueued: [UUID] = []
    func enqueue(_ entryID: UUID) { enqueued.append(entryID) }
    func retry(_ entryID: UUID) {}
    func regenerate(_ entryID: UUID) {}
    func resumePending() {}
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

@MainActor
private struct Harness {
    let container = Fixtures.container()
    let settings = AppSettings(defaults: UserDefaults(suiteName: "capture.tests.\(UUID().uuidString)")!)
    let queue = FakeQueue()
    let sync = FakeSync()
    let service: DefaultCaptureService

    init(language: Language? = nil) {
        settings.defaultLanguage = language
        let queue = queue, sync = sync
        service = DefaultCaptureService(context: container.mainContext, settings: settings,
                                        generation: { queue }, sync: { sync })
    }

    var context: ModelContext { container.mainContext }
    func entries() throws -> [Entry] { try context.fetch(FetchDescriptor<Entry>()) }

    /// 直接入库一个已有条目（模拟生成完成后 lemma 已更新）
    func insert(language: Language, lemma: String, inputText: String, sentence: String? = nil) throws -> Entry {
        let e = Entry(language: language, lemma: lemma, inputText: inputText,
                      captures: [CaptureContext(sentence: sentence, sourceType: .manual)], originDeviceID: "other")
        context.insert(e)
        try context.save()
        return e
    }
}

@MainActor
struct CaptureServiceTests {
    @Test func createsPendingEntryAndEnqueues() throws {
        let h = Harness(language: .it)
        let result = try h.service.capture(text: "  sviluppo \n", context: CaptureContext(sentence: " Lo sviluppo è lento. ", sourceType: .manual))
        guard case .created(let id) = result else { Issue.record("应为 created"); return }
        let entries = try h.entries()
        #expect(entries.count == 1)
        let e = try #require(entries.first)
        #expect(e.id == id)
        #expect(e.inputText == "sviluppo")
        #expect(e.lemma == "sviluppo")
        #expect(e.language == .it)
        #expect(e.generationStatus == .pending)
        #expect(e.originDeviceID == h.settings.deviceID)
        #expect(e.captures.map(\.sentence) == ["Lo sviluppo è lento."])
        #expect(h.queue.enqueued == [id])
        #expect(h.sync.events == [.entryUpsert(e.snapshot())])
    }

    @Test func defaultsToEnglishWhenNoDefaultLanguage() throws {
        let h = Harness()
        try h.service.capture(text: "phase", context: CaptureContext(sourceType: .intent))
        #expect(try h.entries().first?.language == .en)
    }

    @Test func emptyInputThrows() throws {
        let h = Harness()
        #expect(throws: CaptureError.emptyInput) { try h.service.capture(text: " \n\t ", context: CaptureContext(sourceType: .manual)) }
        #expect(try h.entries().isEmpty)
        #expect(h.queue.enqueued.isEmpty)
        #expect(h.sync.events.isEmpty)
    }

    @Test func dedupByInputTextIgnoresCaseButNotAccents() throws {
        let h = Harness()
        let first = try h.service.capture(text: "Città", context: CaptureContext(sentence: "Una bella città.", sourceType: .manual))
        let second = try h.service.capture(text: "CITTÀ", context: CaptureContext(sentence: "La città dorme.", sourceType: .service))
        #expect(second == .merged(first.entryID))
        let entries = try h.entries()
        #expect(entries.count == 1)
        #expect(entries[0].captures.map(\.sentence) == ["Una bella città.", "La città dorme."])
        #expect(entries[0].captures.last?.sourceType == .service)
        #expect(h.queue.enqueued == [first.entryID])
    }

    /// 意大利语中只差重音的是不同的词
    @Test func accentDifferenceIsNotDuplicate() throws {
        let h = Harness(language: .it)
        let da = try h.service.capture(text: "da", context: CaptureContext(sourceType: .manual))
        let dà = try h.service.capture(text: "dà", context: CaptureContext(sourceType: .manual))
        guard case .created = dà else { Issue.record("dà 应新建词条"); return }
        #expect(dà.entryID != da.entryID)
        #expect(try h.entries().count == 2)
    }

    @Test func dedupNormalizesApostrophesSpacesAndEdgePunctuation() throws {
        let h = Harness()
        let first = try h.service.capture(text: "don't", context: CaptureContext(sourceType: .manual))
        #expect(try h.service.capture(text: "don’t", context: CaptureContext(sourceType: .manual)) == .merged(first.entryID))
        let phrase = try h.service.capture(text: "“put  up\nwith,”", context: CaptureContext(sourceType: .service))
        #expect(try h.entries().first { $0.id == phrase.entryID }?.inputText == "put up with")
        #expect(try h.service.capture(text: "put up with", context: CaptureContext(sourceType: .manual)) == .merged(phrase.entryID))
    }

    @Test func overlongInputOrSentenceIsRejected() throws {
        let h = Harness()
        let long = String(repeating: "a ", count: AppConfig.Capture.maxInputLength)
        #expect(throws: CaptureError.inputTooLong) { try h.service.capture(text: long, context: CaptureContext(sourceType: .service)) }
        let sentence = String(repeating: "x", count: AppConfig.Capture.maxSentenceLength + 1)
        #expect(throws: CaptureError.sentenceTooLong) {
            try h.service.capture(text: "phase", context: CaptureContext(sentence: sentence, sourceType: .intent))
        }
        #expect(try h.entries().isEmpty)
        #expect(h.sync.events.isEmpty)
    }

    @Test func dedupByInputTextAcrossLanguages() throws {
        let h = Harness(language: .it)
        let existing = try h.insert(language: .en, lemma: "pizza", inputText: "Pizzas")
        let r = try h.service.capture(text: "pizzas", context: CaptureContext(sentence: "Due pizze.", sourceType: .manual))
        #expect(r == .merged(existing.id))
    }

    @Test func dedupByLemma() throws {
        let h = Harness()
        let existing = try h.insert(language: .en, lemma: "run", inputText: "ran")
        let r = try h.service.capture(text: "Run", context: CaptureContext(sentence: "I run daily.", sourceType: .manual))
        #expect(r == .merged(existing.id))
        #expect(existing.captures.count == 2)
        #expect(h.queue.enqueued.isEmpty)
    }

    @Test func dedupByLemmaSameLanguage() throws {
        let h = Harness(language: .it)
        let existing = try h.insert(language: .it, lemma: "andare", inputText: "andò")
        #expect(try h.service.capture(text: "Andare", context: CaptureContext(sourceType: .manual)) == .merged(existing.id))
    }

    @Test func lemmaInOtherLanguageIsNotDuplicate() throws {
        let h = Harness(language: .it)
        let existing = try h.insert(language: .en, lemma: "case", inputText: "cases")
        let r = try h.service.capture(text: "case", context: CaptureContext(sourceType: .manual))
        guard case .created(let id) = r else { Issue.record("应为 created"); return }
        #expect(id != existing.id)
        #expect(try h.entries().count == 2)
        #expect(h.queue.enqueued == [id])
    }

    @Test func mergeDoesNotDuplicateSentence() throws {
        let h = Harness()
        let first = try h.service.capture(text: "phase", context: CaptureContext(sentence: "We're in the early phase.", sourceType: .manual))
        h.sync.events.removeAll()
        let r = try h.service.capture(text: "PHASE", context: CaptureContext(sentence: "  we're in the early phase. ", sourceType: .intent))
        #expect(r == .merged(first.entryID))
        let e = try #require(try h.entries().first)
        #expect(e.captures.count == 1)
        // 没有新内容：不发事件
        #expect(h.sync.events.isEmpty)
    }

    @Test func mergeWithoutSentenceRecordsOnlyOnce() throws {
        let h = Harness()
        let first = try h.service.capture(text: "phase", context: CaptureContext(sourceType: .manual))
        #expect(try h.service.capture(text: "phase", context: CaptureContext(sentence: "  ", sourceType: .intent)) == .merged(first.entryID))
        #expect(try h.entries().first?.captures.count == 1)
    }

    @Test func mergeEmitsUpsertAndUpdatesTimestamp() throws {
        let h = Harness()
        let existing = try h.insert(language: .en, lemma: "phase", inputText: "phase", sentence: "Old sentence.")
        let before = existing.updatedAt
        h.sync.events.removeAll()
        try h.service.capture(text: "phase", context: CaptureContext(sentence: "New sentence.", sourceType: .manual))
        #expect(existing.updatedAt > before)
        #expect(h.sync.events == [.entryUpsert(existing.snapshot())])
        #expect(h.queue.enqueued.isEmpty)
    }
}

struct CaptureMatchingTests {
    @Test func keyFoldsCaseButKeepsAccents() {
        #expect(CaptureMatching.key(" Città ") == CaptureMatching.key("CITTÀ"))
        #expect(CaptureMatching.key("perché") != CaptureMatching.key("perche"))
        #expect(CaptureMatching.key("è") != CaptureMatching.key("e"))
        #expect(CaptureMatching.key("casa") != CaptureMatching.key("cassa"))
        #expect(CaptureMatching.key("l’amico") == CaptureMatching.key("L'amico"))
        #expect(CaptureMatching.key("ciao,") == CaptureMatching.key("ciao"))
    }
}

@MainActor
struct AddWordIntentTests {
    @Test func messages() {
        let id = UUID()
        #expect(CaptureMessages.message(for: .created(id), text: "phase") == String(localized: "Added to R-Flashcards: \("phase")"))
        #expect(CaptureMessages.message(for: .merged(id), text: "phase") == String(localized: "Already there. Sentence added: \("phase")"))
    }

    @Test func runCreatesThenMergesWithIntentSource() throws {
        let h = Harness()
        #expect(try AddWordIntent.run(text: " phase ", context: "A new phase.", using: h.service) == String(localized: "Added to R-Flashcards: \("phase")"))
        #expect(try AddWordIntent.run(text: "Phase", context: "Another phase.", using: h.service) == String(localized: "Already there. Sentence added: \("Phase")"))
        let e = try #require(try h.entries().first)
        #expect(e.captures.allSatisfy { $0.sourceType == .intent })
        #expect(e.captures.count == 2)
    }

    @Test func runEmptyInputThrows() {
        let h = Harness()
        #expect(throws: CaptureError.emptyInput) { try AddWordIntent.run(text: "  ", context: nil, using: h.service) }
    }

    #if os(macOS)
    @Test func servicesMenuUsesServiceSource() throws {
        let h = Harness()
        let service = h.service
        let provider = ServicesMenuProvider(capture: { service })
        try provider.handle("phase")
        #expect(try h.entries().first?.captures.first?.sourceType == .service)
        #expect(ServicesMenuProvider.errorMessage(CaptureError.emptyInput) == String(localized: "There is no text to add"))
        #expect(ServicesMenuProvider.errorMessage(CaptureError.inputTooLong) == CaptureError.inputTooLong.errorDescription)
    }
    #endif
}
