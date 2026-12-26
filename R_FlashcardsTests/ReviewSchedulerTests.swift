//
//  ReviewSchedulerTests.swift
//  FSRS 增量 / 重放一致性、撤销、队列、统计
//

import Testing
import Foundation
import SwiftData
@testable import R_Flashcards

// MARK: - 测试辅助

final class ReviewFakeSyncEngine: SyncEngine {
    private(set) var events: [SyncEvent] = []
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
struct ReviewTestEnv {
    let container: ModelContainer
    let settings: AppSettings
    let sync = ReviewFakeSyncEngine()
    let scheduler: FSRSReviewScheduler
    var context: ModelContext { container.mainContext }

    static let rome: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Rome")!
        return c
    }()

    init(calendar: Calendar = ReviewTestEnv.rome) {
        container = Fixtures.container()
        settings = AppSettings(defaults: UserDefaults(suiteName: "tests.review.\(UUID().uuidString)")!)
        let sync = self.sync
        scheduler = FSRSReviewScheduler(context: container.mainContext, settings: settings, sync: sync, calendar: calendar)
    }

    @discardableResult
    func entry(_ lemma: String = "phase", createdAt: Date, status: GenerationStatus = .ready,
               sentence: String? = nil) throws -> Entry {
        let captures = sentence.map { [CaptureContext(sentence: $0, sourceType: .manual, capturedAt: createdAt)] } ?? []
        let e = Entry(language: .en, lemma: lemma, inputText: lemma, captures: captures,
                      originDeviceID: settings.deviceID, createdAt: createdAt)
        e.generationStatus = status
        if status == .ready { e.content = Fixtures.content() }
        context.insert(e)
        try context.save()
        return e
    }

    func logs(for entryID: UUID? = nil) throws -> [ReviewLog] {
        let all = try context.fetch(FetchDescriptor<ReviewLog>())
        return entryID.map { id in all.filter { $0.entryID == id } } ?? all
    }
}

/// 2026-10-10 12:00 UTC
private let base = Date(timeIntervalSince1970: 1_791_633_600)
private let minute: TimeInterval = 60
private let day: TimeInterval = 24 * 60 * 60

// MARK: - 增量 = 重放

@MainActor
struct ReviewReplayTests {
    nonisolated static let sequences: [[(Rating, TimeInterval)]] = [
        [(.good, 0), (.good, 10 * minute), (.good, 2 * day), (.good, 9 * day)],
        [(.again, 0), (.hard, 1 * minute), (.good, 12 * minute), (.again, 3 * day), (.good, 3 * day + 10 * minute), (.good, 8 * day)],
        [(.hard, 0), (.hard, 6 * minute), (.hard, 1 * day), (.hard, 4 * day)],
        [(.again, 0), (.again, 1 * minute), (.again, 2 * minute), (.good, 30 * minute), (.hard, 5 * day), (.again, 40 * day), (.good, 41 * day)],
        // 秒以下的时间：验证毫秒规整后增量与重放一致
        [(.good, 0.123_456), (.good, 1 * day + 0.987_654), (.again, 7 * day + 0.5)],
    ]

    @Test(arguments: sequences.indices)
    func incrementalMatchesReplay(_ index: Int) throws {
        let env = ReviewTestEnv()
        let entry = try env.entry(createdAt: base - day)
        for (rating, offset) in Self.sequences[index] {
            try env.scheduler.record(rating, for: entry, at: base + offset)
        }
        let incremental = entry.schedule
        #expect(incremental.reps == Self.sequences[index].count)

        try env.scheduler.rebuildSchedule(for: [entry.id])
        #expect(entry.schedule == incremental)

        // 与纯计算器直接重放也一致
        let direct = try FSRSCalculator().replay(
            Self.sequences[index].map { (rating: $0.0, at: FSRSReviewScheduler.normalized(base + $0.1)) },
            createdAt: entry.createdAt)
        #expect(direct == incremental)
    }

    @Test func shuffledLogsReplayDeterministically() throws {
        let sequence = Self.sequences[1]
        var results: [ScheduleState] = []
        for seed in 0..<4 {
            let env = ReviewTestEnv()
            let entry = try env.entry(createdAt: base - day)
            var logs = sequence.enumerated().map { i, item in
                ReviewLog(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", i))!,
                          entryID: entry.id, rating: item.0, reviewedAt: base + item.1, deviceID: "other")
            }
            // 不同的插入顺序（模拟同步合并）
            logs = seed % 2 == 0 ? logs.reversed() : logs.shuffled()
            logs.forEach(env.context.insert)
            try env.context.save()
            try env.scheduler.rebuildSchedule(for: [entry.id])
            results.append(entry.schedule)
        }
        #expect(Set(results.map(\.due)).count == 1)
        #expect(results.allSatisfy { $0 == results[0] })
    }

    @Test func sameTimestampOrderedByID() throws {
        let env = ReviewTestEnv()
        let entry = try env.entry(createdAt: base - day)
        let a = ReviewLog(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!, entryID: entry.id, rating: .again, reviewedAt: base, deviceID: "x")
        let b = ReviewLog(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!, entryID: entry.id, rating: .good, reviewedAt: base, deviceID: "y")
        env.context.insert(b)
        env.context.insert(a)
        try env.scheduler.rebuildSchedule(for: [entry.id])
        let expected = try FSRSCalculator().replay([(.again, base), (.good, base)], createdAt: entry.createdAt)
        #expect(entry.schedule == expected)
    }

    @Test func recordEarlierThanLastFallsBackToReplay() throws {
        let env = ReviewTestEnv()
        let entry = try env.entry(createdAt: base - day)
        try env.scheduler.record(.good, for: entry, at: base + day)
        // 时钟回拨：新评分早于已有日志
        try env.scheduler.record(.again, for: entry, at: base)
        let expected = try FSRSCalculator().replay([(.again, base), (.good, base + day)], createdAt: entry.createdAt)
        #expect(entry.schedule == expected)
    }

    @Test func rebuildWithoutLogsResetsToNewCard() throws {
        let env = ReviewTestEnv()
        let entry = try env.entry(createdAt: base - day)
        try env.scheduler.record(.good, for: entry, at: base)
        try env.context.delete(model: ReviewLog.self)
        try env.scheduler.rebuildSchedule(for: [entry.id])
        #expect(entry.schedule == .new(at: entry.createdAt))
    }

    @Test func recordWritesLogAndEmitsEvent() throws {
        let env = ReviewTestEnv()
        let entry = try env.entry(createdAt: base - day)
        let log = try env.scheduler.record(.hard, for: entry, at: base)
        #expect(log.deviceID == env.settings.deviceID)
        #expect(log.entryID == entry.id)
        #expect(log.rating == .hard)
        #expect(try env.logs().count == 1)
        #expect(env.sync.events == [.review(log.snapshot())])
        #expect(entry.schedule.reps == 1)
        #expect(entry.schedule.lastReviewedAt == log.reviewedAt)
    }

    @Test func reviewDateSurvivesSyncEncoding() throws {
        let env = ReviewTestEnv()
        let entry = try env.entry(createdAt: base - day)
        let log = try env.scheduler.record(.good, for: entry, at: base + 0.123_456_789)
        let decoded = try JSONCoding.decoder.decode(ReviewLogSnapshot.self, from: JSONCoding.encoder.encode(log.snapshot()))
        #expect(decoded.reviewedAt == log.reviewedAt)
    }

    @Test(arguments: [GenerationStatus.pending, .generating, .failed])
    func nonReadyEntryCannotBeReviewed(_ status: GenerationStatus) throws {
        let env = ReviewTestEnv()
        let entry = try env.entry(createdAt: base - day, status: status)
        #expect(throws: ReviewError.entryNotReady) { try env.scheduler.record(.good, for: entry, at: base) }
        #expect(try env.logs().isEmpty)
        #expect(env.sync.events.isEmpty)
        #expect(entry.schedule == .new(at: entry.createdAt))
    }
}

// MARK: - 撤销

@MainActor
struct ReviewUndoTests {
    @Test func undoEqualsReplayWithoutThatLog() throws {
        let env = ReviewTestEnv()
        let entry = try env.entry(createdAt: base - day)
        try env.scheduler.record(.good, for: entry, at: base)
        try env.scheduler.record(.again, for: entry, at: base + 10 * minute)
        let last = try env.scheduler.record(.good, for: entry, at: base + 2 * day)
        let lastID = last.id

        try env.scheduler.undo(last, at: base + 3 * day)

        let expected = try FSRSCalculator().replay([(.good, base), (.again, base + 10 * minute)], createdAt: entry.createdAt)
        #expect(entry.schedule == expected)
        #expect(try env.logs().count == 2)

        let tombstones = try env.context.fetch(FetchDescriptor<SyncTombstone>())
        #expect(tombstones.count == 1)
        #expect(tombstones.first?.targetID == lastID)
        #expect(tombstones.first?.kind == .review)

        guard case let .reviewUndo(logID, entryID, _) = env.sync.events.last else {
            Issue.record("最后一个事件应为 reviewUndo"); return
        }
        #expect(logID == lastID)
        #expect(entryID == entry.id)
    }

    @Test func undoMiddleLogReplaysRemaining() throws {
        let env = ReviewTestEnv()
        let entry = try env.entry(createdAt: base - day)
        try env.scheduler.record(.good, for: entry, at: base)
        let middle = try env.scheduler.record(.again, for: entry, at: base + 1 * day)
        try env.scheduler.record(.good, for: entry, at: base + 2 * day)
        try env.scheduler.undo(middle, at: base + 3 * day)
        let expected = try FSRSCalculator().replay([(.good, base), (.good, base + 2 * day)], createdAt: entry.createdAt)
        #expect(entry.schedule == expected)
    }

    @Test func undoUsesInjectedTime() throws {
        let env = ReviewTestEnv()
        let entry = try env.entry(createdAt: base - day)
        let log = try env.scheduler.record(.good, for: entry, at: base)
        try env.scheduler.undo(log, at: base + day)
        guard case let .reviewUndo(_, _, undoneAt) = env.sync.events.last else {
            Issue.record("最后一个事件应为 reviewUndo"); return
        }
        #expect(undoneAt == base + day)
    }

    @Test func recordRejectsDeletedEntry() throws {
        let env = ReviewTestEnv()
        let entry = try env.entry(createdAt: base - day)
        env.context.delete(entry)
        try env.context.save()
        #expect(throws: ReviewError.entryDeleted) { try env.scheduler.record(.good, for: entry, at: base) }
        #expect(try env.logs().isEmpty)
        #expect(env.sync.events.isEmpty)
    }

    /// 同步合并时日志尚未保存就重放（与游标一起保存）：重放必须看到这些未保存的插入与删除
    @Test func rebuildSeesUnsavedChanges() throws {
        let env = ReviewTestEnv()
        let entry = try env.entry(createdAt: base - day)
        let kept = try env.scheduler.record(.good, for: entry, at: base)
        let removed = try env.scheduler.record(.again, for: entry, at: base + day)
        env.context.delete(removed)
        env.context.insert(ReviewLog(entryID: entry.id, rating: .hard, reviewedAt: base + 2 * day, deviceID: "other"))
        try env.scheduler.rebuildSchedule(for: [entry.id])
        let expected = try FSRSCalculator().replay([(kept.rating, base), (.hard, base + 2 * day)], createdAt: entry.createdAt)
        #expect(entry.schedule == expected)
    }

    @Test func undoOnlyLogRestoresNewCard() throws {
        let env = ReviewTestEnv()
        let entry = try env.entry(createdAt: base - day)
        let log = try env.scheduler.record(.good, for: entry, at: base)
        try env.scheduler.undo(log, at: base + day)
        #expect(entry.schedule == .new(at: entry.createdAt))
        #expect(try env.scheduler.dueQueue(now: base).map(\.id) == [entry.id])
    }
}

// MARK: - 队列与统计

@MainActor
struct ReviewQueueTests {
    @Test func dueQueueFiltersAndSorts() throws {
        let env = ReviewTestEnv()
        let late = try env.entry("late", createdAt: base - 1 * minute)
        let early = try env.entry("early", createdAt: base - 3 * day)
        let middle = try env.entry("middle", createdAt: base - 1 * day)
        try env.entry("future", createdAt: base + 1 * minute)
        try env.entry("pending", createdAt: base - 5 * day, status: .pending)
        try env.entry("failed", createdAt: base - 5 * day, status: .failed)
        let reviewed = try env.entry("reviewed", createdAt: base - 4 * day)
        try env.scheduler.record(.good, for: reviewed, at: base - 1 * minute)   // 下次复习在之后

        let queue = try env.scheduler.dueQueue(now: base)
        #expect(queue.map(\.id) == [early.id, middle.id, late.id])
    }

    @Test func dueEqualToNowIsIncluded() throws {
        let env = ReviewTestEnv()
        let e = try env.entry(createdAt: base)
        #expect(try env.scheduler.dueQueue(now: base).map(\.id) == [e.id])
    }

    @Test func statsAcrossMidnight() throws {
        let env = ReviewTestEnv()
        let cal = ReviewTestEnv.rome
        // 罗马时间 2026-10-10 00:30
        let now = cal.date(from: DateComponents(year: 2026, month: 10, day: 10, hour: 0, minute: 30))!
        let midnight = cal.startOfDay(for: now)
        let tomorrow = cal.date(byAdding: .day, value: 1, to: midnight)!

        try env.entry("dueTonight", createdAt: tomorrow - minute)       // 明天 0 点前到期 → 计入
        try env.entry("dueTomorrow", createdAt: tomorrow)               // 正好明天 0 点 → 不计入
        try env.entry("overdue", createdAt: now - 3 * day)              // 已到期 → 计入
        try env.entry("pending", createdAt: now - day, status: .generating)

        let id = UUID()
        for (rating, at) in [(Rating.good, midnight - 10 * minute),     // 昨天 23:50
                             (.again, midnight + 10 * minute),          // 今天 00:10
                             (.hard, midnight + 20 * minute),           // 今天 00:20
                             (.again, now - 10 * day),
                             (.good, now - 31 * day)] {                 // 窗口外
            env.context.insert(ReviewLog(entryID: id, rating: rating, reviewedAt: at, deviceID: "d"))
        }
        try env.context.save()

        let stats = try env.scheduler.stats(now: now)
        #expect(stats.dueCount == 2)
        #expect(stats.reviewedToday == 2)
        // 窗口内：good, again, hard, again → (good + hard) / 4
        #expect(stats.retention30d == 0.5)
    }

    @Test func statsWithoutLogs() throws {
        let env = ReviewTestEnv()
        let stats = try env.scheduler.stats(now: base)
        #expect(stats == ReviewStats(dueCount: 0, reviewedToday: 0, retention30d: nil))
    }
}
