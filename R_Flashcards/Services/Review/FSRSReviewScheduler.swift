//
//  FSRSReviewScheduler.swift
//  R-Flashcards
//
//  ReviewScheduler 的 FSRS-6 实现。
//  **全工程只有本类调用 `Entry.applyReplayedSchedule`**：schedule 永远是 ReviewLog 的推导结果。
//

import Foundation
import SwiftData

nonisolated enum ReviewError: Error, Equatable, CustomStringConvertible {
    /// 只有生成完成的词条可以评分
    case entryNotReady
    /// 词条已被删除（例如另一台设备的删除刚刚同步过来）
    case entryDeleted

    var description: String {
        switch self {
        case .entryNotReady: String(localized: "This entry isn’t ready to review yet")
        case .entryDeleted: String(localized: "This entry was deleted")
        }
    }
}

final class FSRSReviewScheduler: ReviewScheduler {
    private let context: ModelContext
    private let deviceID: String
    private let sync: () -> any SyncEngine
    private let calendar: Calendar
    private let calculator: FSRSCalculator

    /// `sync` 延迟取用，保证 AppServices 替换同步实现后总是发到当前实例。
    /// `calendar` 默认跟随系统（跨时区 / 夏令时后「今天」的边界随之更新）
    init(context: ModelContext, settings: AppSettings, sync: @escaping () -> any SyncEngine,
         calendar: Calendar = .autoupdatingCurrent, calculator: FSRSCalculator = FSRSCalculator()) {
        self.context = context
        self.deviceID = settings.deviceID
        self.sync = sync
        self.calendar = calendar
        self.calculator = calculator
    }

    convenience init(context: ModelContext, settings: AppSettings, sync: any SyncEngine, calendar: Calendar = .autoupdatingCurrent) {
        self.init(context: context, settings: settings, sync: { sync }, calendar: calendar)
    }

    // MARK: 评分

    /// 先算出新状态，成功后再一次性写入日志、schedule 与 outbox 事件；任何一步失败都回滚，不留孤儿日志
    @discardableResult
    func record(_ rating: Rating, for entry: Entry, at date: Date) throws -> ReviewLog {
        guard entry.isAlive else { throw ReviewError.entryDeleted }
        guard entry.generationStatus == .ready else { throw ReviewError.entryNotReady }
        let reviewedAt = Self.normalized(date)
        let log = ReviewLog(entryID: entry.id, rating: rating, reviewedAt: reviewedAt, deviceID: deviceID)

        let current = entry.schedule
        let next: ScheduleState
        if let last = current.lastReviewedAt, last >= reviewedAt {
            // 新日志不是最晚的一条（时钟回拨 / 同一时刻）：增量计算不成立，改为全量重放
            next = try replayed(try logs(of: entry.id) + [log], createdAt: entry.createdAt)
        } else {
            next = try calculator.next(current, rating: rating, at: reviewedAt)
        }
        try context.commit {
            context.insert(log)
            entry.applyReplayedSchedule(next)
            sync().emit(.review(log.snapshot()))
        }
        return log
    }

    func undo(_ log: ReviewLog, at date: Date) throws {
        let logID = log.id
        let entryID = log.entryID
        let undoneAt = Self.normalized(date)
        let entry = try fetchEntries([entryID]).first
        let next = try entry.map { e in
            try replayed(try logs(of: entryID).filter { $0.id != logID }, createdAt: e.createdAt)
        }
        try context.commit {
            context.delete(log)
            if let entry, let next { entry.applyReplayedSchedule(next) }
            try SyncMerger(context: context).recordTombstone(logID, kind: .review, at: undoneAt)
            sync().emit(.reviewUndo(logID: logID, entryID: entryID, undoneAt: undoneAt))
        }
    }

    /// 重放这些条目并写回（不保存：同步合并时与合并结果、游标一起保存）
    func rebuildSchedule(for entryIDs: Set<UUID>) throws {
        guard !entryIDs.isEmpty else { return }
        let entries = try fetchEntries(entryIDs)
        let logsByEntry = Dictionary(grouping: try logs(of: Set(entries.map(\.id))), by: \.entryID)
        for entry in entries {
            entry.applyReplayedSchedule(try replayed(logsByEntry[entry.id] ?? [], createdAt: entry.createdAt))
        }
    }

    // MARK: 队列与统计

    func dueQueue(now: Date) throws -> [Entry] {
        let ready = GenerationStatus.ready.rawValue
        let descriptor = FetchDescriptor<Entry>(
            predicate: #Predicate { $0.generationStatusRaw == ready && $0.due <= now },
            sortBy: [SortDescriptor(\.due), SortDescriptor(\.createdAt)])
        return try context.fetch(descriptor)
    }

    func stats(now: Date) throws -> ReviewStats {
        let startOfToday = calendar.startOfDay(for: now)
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        let windowStart = calendar.date(byAdding: .day, value: -AppConfig.Review.retentionWindowDays, to: now) ?? now
        let ready = GenerationStatus.ready.rawValue

        let dueCount = try context.fetchCount(FetchDescriptor<Entry>(
            predicate: #Predicate { $0.generationStatusRaw == ready && $0.due < startOfTomorrow }))
        let reviewedToday = try context.fetchCount(FetchDescriptor<ReviewLog>(
            predicate: #Predicate { $0.reviewedAt >= startOfToday && $0.reviewedAt < startOfTomorrow }))

        let again = Rating.again.rawValue
        let total = try context.fetchCount(FetchDescriptor<ReviewLog>(
            predicate: #Predicate { $0.reviewedAt >= windowStart && $0.reviewedAt <= now }))
        let failed = try context.fetchCount(FetchDescriptor<ReviewLog>(
            predicate: #Predicate { $0.reviewedAt >= windowStart && $0.reviewedAt <= now && $0.ratingRaw == again }))
        let retention: Double? = total == 0 ? nil : Double(total - failed) / Double(total)

        return ReviewStats(dueCount: dueCount, reviewedToday: reviewedToday, retention30d: retention)
    }

    // MARK: 重放

    /// 从空卡开始按 `(reviewedAt, id)` 重放这些日志
    private func replayed(_ logs: [ReviewLog], createdAt: Date) throws -> ScheduleState {
        let ordered = logs.sorted(by: Self.replayOrder).map { (rating: $0.rating, at: $0.reviewedAt) }
        return try calculator.replay(ordered, createdAt: createdAt)
    }

    /// 重放顺序：先按时间，同一时刻按 id 字符串，保证各设备结果一致
    static func replayOrder(_ a: ReviewLog, _ b: ReviewLog) -> Bool {
        if a.reviewedAt != b.reviewedAt { return a.reviewedAt < b.reviewedAt }
        return a.id.uuidString < b.id.uuidString
    }

    /// 把复习时间规整到同步格式（ISO8601 毫秒）能精确往返的值。
    /// fuzz 种子含复习时间，若本机用全精度、对端用解码后的毫秒精度，两边重放结果会不同。
    nonisolated static func normalized(_ date: Date) -> Date {
        date.wireNormalized
    }

    private func fetchEntries(_ ids: Set<UUID>) throws -> [Entry] {
        try Self.chunks(of: ids).flatMap { list in
            try context.fetch(FetchDescriptor<Entry>(predicate: #Predicate { list.contains($0.id) }))
        }
    }

    private func logs(of entryID: UUID) throws -> [ReviewLog] {
        try context.fetch(FetchDescriptor<ReviewLog>(predicate: #Predicate { $0.entryID == entryID }))
    }

    private func logs(of entryIDs: Set<UUID>) throws -> [ReviewLog] {
        try Self.chunks(of: entryIDs).flatMap { list in
            try context.fetch(FetchDescriptor<ReviewLog>(predicate: #Predicate { list.contains($0.entryID) }))
        }
    }

    /// `IN` 查询分批，避免一次传入过多 SQL 变量（首次同步可能有上千个条目）
    private static func chunks(of ids: Set<UUID>) -> [[UUID]] {
        let all = Array(ids)
        return stride(from: 0, to: all.count, by: AppConfig.Review.fetchBatchSize).map {
            Array(all[$0..<min($0 + AppConfig.Review.fetchBatchSize, all.count)])
        }
    }
}
