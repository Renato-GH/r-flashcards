//
//  LibraryTests.swift
//  词条删除、编辑加锁、解除锁定
//

import Testing
import Foundation
import SwiftData
@testable import R_Flashcards

@MainActor
private final class LibRecordingSync: SyncEngine {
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
struct EntryActionsTests {
    private func makeEntry(_ context: ModelContext) -> Entry {
        let entry = Entry(language: .en, lemma: "phase", inputText: "phase", originDeviceID: "dev")
        entry.content = Fixtures.content()
        entry.generationStatus = .ready
        context.insert(entry)
        context.insert(ReviewLog(entryID: entry.id, rating: .good, reviewedAt: .now, deviceID: "dev"))
        try? context.save()
        return entry
    }

    @Test func deleteRemovesLogsWritesTombstoneAndEmits() throws {
        let container = Fixtures.container()
        let context = container.mainContext
        let sync = LibRecordingSync()
        let entry = makeEntry(context)
        let id = entry.id
        let at = Date(timeIntervalSince1970: 1_790_000_000)

        try EntryActions(context: context, sync: sync).delete(entry, at: at)

        #expect(try context.fetch(FetchDescriptor<Entry>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<ReviewLog>()).isEmpty)
        let tomb = try #require(try context.fetch(FetchDescriptor<SyncTombstone>()).first)
        #expect(tomb.targetID == id && tomb.kind == .entry && tomb.deletedAt == at)
        #expect(sync.events == [.entryDelete(entryID: id, deletedAt: at)])
    }

    @Test func saveEditLocksOnlyChangedGroups() throws {
        let container = Fixtures.container()
        let context = container.mainContext
        let sync = LibRecordingSync()
        let entry = makeEntry(context)
        var edited = Fixtures.content()
        edited.senses[0].glossZh = "相位"
        edited.morphology.notes = "note"

        let groups = EntryEditView.changedGroups(from: Fixtures.content(), to: edited)
        #expect(groups == [.senses, .morphology])
        try EntryActions(context: context, sync: sync).saveEdit(entry, content: edited, editedGroups: groups)

        #expect(entry.content == edited)
        #expect(entry.lockedFields == [.senses, .morphology])
        #expect(sync.events.count == 1)
    }

    @Test func invalidEditIsRejectedAndContentUnchanged() {
        let container = Fixtures.container()
        let context = container.mainContext
        let sync = LibRecordingSync()
        let entry = makeEntry(context)
        var broken = Fixtures.content()
        broken.examples = []

        #expect(throws: ContentValidationError.noExamples) {
            try EntryActions(context: context, sync: sync).saveEdit(entry, content: broken, editedGroups: [.examples])
        }
        #expect(entry.content == Fixtures.content())
        #expect(entry.lockedFields.isEmpty)
        #expect(sync.events.isEmpty)
    }

    @Test func unlockOnSaveRemovesGroups() throws {
        let container = Fixtures.container()
        let context = container.mainContext
        let sync = LibRecordingSync()
        let entry = makeEntry(context)
        entry.lockedFields = [.senses, .pronunciation]
        try EntryActions(context: context, sync: sync).saveEdit(entry, content: Fixtures.content(), editedGroups: [], unlocking: [.pronunciation])
        #expect(entry.lockedFields == [.senses])
        #expect(sync.events.count == 1)
    }

    @Test func saveWithoutChangesDoesNothing() throws {
        let container = Fixtures.container()
        let context = container.mainContext
        let sync = LibRecordingSync()
        let entry = makeEntry(context)
        let updatedAt = entry.updatedAt
        try EntryActions(context: context, sync: sync).saveEdit(entry, content: Fixtures.content(), editedGroups: [])
        #expect(entry.updatedAt == updatedAt)
        #expect(sync.events.isEmpty)
    }

    /// 编辑页打开期间发音被词典补正：只保存改动过的释义，不把发音回退成打开时的快照
    @Test func saveEditKeepsBackgroundChangesToOtherGroups() throws {
        let container = Fixtures.container()
        let context = container.mainContext
        let sync = LibRecordingSync()
        let entry = makeEntry(context)
        let opened = try #require(entry.content)

        var enriched = opened
        enriched.pronunciation.ipaUS = "feɪz-dict"
        enriched.pronunciation.source = .dictionary
        enriched.pronunciation.dictionaryName = "NOAD"
        entry.content = enriched
        try context.save()

        var edited = opened
        edited.senses[0].glossZh = "阶段（改）"
        try EntryActions(context: context, sync: sync).saveEdit(entry, content: edited,
                                                                 editedGroups: EntryEditView.changedGroups(from: opened, to: edited))
        #expect(entry.content?.senses == edited.senses)
        #expect(entry.content?.pronunciation == enriched.pronunciation)
        #expect(entry.lockedFields == [.senses])
    }

    @Test func editedPronunciationDropsDictionaryName() throws {
        let container = Fixtures.container()
        let context = container.mainContext
        let sync = LibRecordingSync()
        let entry = makeEntry(context)
        var edited = try #require(entry.content)
        edited.pronunciation.dictionaryName = "NOAD"
        edited.pronunciation.ipaUS = "fez"
        try EntryActions(context: context, sync: sync).saveEdit(entry, content: edited, editedGroups: [.pronunciation])
        #expect(entry.content?.pronunciation.ipaUS == "fez")
        #expect(entry.content?.pronunciation.dictionaryName == nil)
    }
}

struct LibraryFilterTests {
    @Test func filterMatches() {
        #expect(LibraryFilter.all.matches(language: .it, status: .generating, isPronunciationUnverified: false))
        #expect(LibraryFilter.language(.en).matches(language: .en, status: .ready, isPronunciationUnverified: false))
        #expect(!LibraryFilter.language(.en).matches(language: .it, status: .ready, isPronunciationUnverified: false))
        #expect(LibraryFilter.attention.matches(language: .en, status: .failed, isPronunciationUnverified: false))
        #expect(LibraryFilter.attention.matches(language: .en, status: .ready, isPronunciationUnverified: true))
        #expect(!LibraryFilter.attention.matches(language: .en, status: .ready, isPronunciationUnverified: false))
        #expect(!LibraryFilter.attention.matches(language: .en, status: .generating, isPronunciationUnverified: true))
    }

    @Test func dueLabelCountsCalendarDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 11, hour: 22))!
        func at(_ day: Int, _ hour: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour))! }
        func text(_ due: Date) -> String {
            EntryStatusLabel(status: .ready, isPronunciationUnverified: false, due: due, now: now, calendar: calendar).text
        }
        #expect(text(at(9, 8)) == String(localized: "Today"))   // 已过期
        #expect(text(at(11, 23)) == String(localized: "Today"))
        #expect(text(at(12, 1)) == String(localized: "\(1) days"))
        #expect(text(at(14, 9)) == String(localized: "\(3) days"))
    }

    @Test func statusLabelPriority() {
        let now = Date.now
        #expect(EntryStatusLabel(status: .failed, isPronunciationUnverified: true, due: now, now: now) == .failed)
        #expect(EntryStatusLabel(status: .generating, isPronunciationUnverified: true, due: now, now: now) == .generating)
        #expect(EntryStatusLabel(status: .ready, isPronunciationUnverified: true, due: now, now: now) == .unverified)
        #expect(EntryStatusLabel(status: .ready, isPronunciationUnverified: false, due: now, now: now) == .due(days: 0))
    }

    @Test func fitWidthFollowsLongestWordAndClamps() {
        // 每个字符 10pt，便于验算
        let measure: (String, AppFont) -> CGFloat = { text, _ in CGFloat(text.count * 10) }
        let layout = AppConfig.Layout.self
        let short = LibraryFitWidth.Row(lemma: "da", language: "IT", status: .due(days: 3))
        let long = LibraryFitWidth.Row(lemma: "serendipity", language: "EN", status: .due(days: 12))
        // serendipity(110) + 8 + EN(20) + 8 + 状态标签（文字随界面语言变化）+ 留白
        let label = measure(EntryStatusLabel.due(days: 12).text, .caption)
        let expected = 110 + layout.groupSpacing + 20 + layout.groupSpacing + label + layout.libraryRowChrome
        #expect(LibraryFitWidth.width(rows: [short, long], measure: measure) == expected)
        #expect(LibraryFitWidth.width(rows: [short], measure: measure) == layout.libraryListMinWidth)
        let huge = LibraryFitWidth.Row(lemma: String(repeating: "x", count: 100), language: "EN", status: .failed)
        #expect(LibraryFitWidth.width(rows: [huge], measure: measure) == layout.libraryListMaxWidth)
        #expect(LibraryFitWidth.width(rows: [], measure: measure) == layout.libraryListMinWidth)
    }
}
