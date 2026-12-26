//
//  ReviewInterfaces.swift
//  R-Flashcards
//
//  复习服务接口。
//

import Foundation

nonisolated struct ReviewStats: Sendable, Equatable {
    /// due 早于明天 0 点的 ready 条目数
    var dueCount: Int
    var reviewedToday: Int
    /// 近 30 天 (good + hard) / 全部；无记录时为 nil
    var retention30d: Double?

    /// 今日进度：今日已复习 ÷（今日已复习 + 待复习）；两者都为 0 时为 nil（不设目标）
    var todayProgress: Double? {
        let total = reviewedToday + dueCount
        guard total > 0 else { return nil }
        return Double(reviewedToday) / Double(total)
    }
}

@MainActor protocol ReviewScheduler: AnyObject {
    /// 写 ReviewLog + 增量更新 schedule + 发出 review 事件（同一次保存）
    @discardableResult func record(_ rating: Rating, for entry: Entry, at: Date) throws -> ReviewLog
    /// 撤销一次评分：删除该日志、重放该条目、发出 review.undo 事件（同一次保存）
    func undo(_ log: ReviewLog, at: Date) throws
    /// 合并同步后全量重放（不保存，由调用方与合并结果一起保存）
    func rebuildSchedule(for entryIDs: Set<UUID>) throws
    /// due ≤ now 的 ready 条目，按 due 升序
    func dueQueue(now: Date) throws -> [Entry]
    func stats(now: Date) throws -> ReviewStats
}
