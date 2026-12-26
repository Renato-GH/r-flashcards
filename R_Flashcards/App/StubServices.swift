//
//  StubServices.swift
//  R-Flashcards
//
//  空实现：AppServices 两阶段初始化中的占位（真实实现见各 Services 目录）。
//

import Foundation
import SwiftData

nonisolated enum StubError: Error { case notImplemented }

final class StubGenerationQueue: GenerationQueue {
    func enqueue(_ entryID: UUID) {}
    func retry(_ entryID: UUID) {}
    func regenerate(_ entryID: UUID) {}
    func resumePending() {}
}

nonisolated struct StubDictionaryLookup: DictionaryLookup {
    func lookup(_ term: String) -> [DictionaryExcerpt] { [] }
}

final class StubEnrichmentService: EnrichmentService {
    func enrichUnverified() async {}
}

final class StubSpeechPlayer: SpeechPlayer {
    func play(_ text: String, language: Language, speed: PlaybackSpeed) async -> String? { nil }
    func stop() {}
    func prefetch(_ texts: [String], language: Language) {}
}

final class StubReviewScheduler: ReviewScheduler {
    private let context: ModelContext
    init(context: ModelContext) { self.context = context }

    func record(_ rating: Rating, for entry: Entry, at: Date) throws -> ReviewLog { throw StubError.notImplemented }
    func undo(_ log: ReviewLog, at: Date) throws { throw StubError.notImplemented }
    func rebuildSchedule(for entryIDs: Set<UUID>) throws {}
    func dueQueue(now: Date) throws -> [Entry] {
        let ready = GenerationStatus.ready.rawValue
        let descriptor = FetchDescriptor<Entry>(predicate: #Predicate { $0.generationStatusRaw == ready && $0.due <= now },
                                                sortBy: [SortDescriptor(\.due)])
        return try context.fetch(descriptor)
    }
    func stats(now: Date) throws -> ReviewStats { ReviewStats(dueCount: try dueQueue(now: now).count, reviewedToday: 0, retention30d: nil) }
}

final class StubSyncEngine: SyncEngine {
    var folderStatus: SyncFolderStatus { .notConfigured }
    var lastSyncAt: Date? { nil }
    func chooseFolder(_ url: URL) throws { throw StubError.notImplemented }
    func emit(_ event: SyncEvent) {}
    func syncNow() async {}
    func audioDirectory() -> URL? { nil }
    func exportJSON() throws -> Data { throw StubError.notImplemented }
    func importJSON(_ data: Data) throws -> ImportSummary { throw StubError.notImplemented }
}

/// 最小收词：不去重，直接入库为 pending 并入队
final class StubCaptureService: CaptureService {
    private let context: ModelContext
    private let settings: AppSettings
    private let generation: () -> any GenerationQueue
    private let sync: () -> any SyncEngine

    init(context: ModelContext, settings: AppSettings, generation: @escaping () -> any GenerationQueue, sync: @escaping () -> any SyncEngine) {
        self.context = context
        self.settings = settings
        self.generation = generation
        self.sync = sync
    }

    func capture(text: String, context capture: CaptureContext) throws -> CaptureResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CaptureError.emptyInput }
        let entry = Entry(language: settings.defaultLanguage ?? .en, lemma: trimmed, inputText: trimmed,
                          captures: [capture], originDeviceID: settings.deviceID)
        try context.commit {
            context.insert(entry)
            sync().emit(.entryUpsert(entry.snapshot()))
        }
        generation().enqueue(entry.id)
        return .created(entry.id)
    }
}
