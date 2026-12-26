//
//  SyncMerger.swift
//  R-Flashcards
//
//  合并逻辑：只接收解码后的事件，不碰文件夹。
//  所有规则都可交换、可重复执行，因此重复导入同一文件 / 重置游标后重读结果不变（幂等）。
//  不写 schedule：受影响条目由调用方交给 ReviewScheduler.rebuildSchedule 重放。
//

import Foundation
import SwiftData

/// 一批合并的累计结果
nonisolated struct MergeOutcome: Sendable, Equatable {
    /// 需要重放 schedule 的条目
    var affectedEntryIDs: Set<UUID> = []
    /// 实际插入或覆盖的条目
    var appliedEntries: [EntrySnapshot] = []
    /// 实际删除的条目数
    var deletedEntries = 0
    /// 实际插入的复习日志
    var insertedLogs: [ReviewLogSnapshot] = []
    /// 实际删除的复习日志数（review.undo）
    var removedLogs = 0
}

struct SyncMerger {
    let context: ModelContext

    // MARK: 应用事件

    func apply(_ event: SyncEvent, into outcome: inout MergeOutcome) throws {
        switch event {
        case .entryUpsert(let s): try upsert(s, into: &outcome)
        case .entryDelete(let id, let deletedAt): try delete(entryID: id, at: deletedAt, into: &outcome)
        case .review(let log): try insertReview(log, into: &outcome)
        case .reviewUndo(let logID, let entryID, let undoneAt): try undoReview(logID: logID, entryID: entryID, at: undoneAt, into: &outcome)
        }
    }

    /// upsert：已删除（有 entry 墓碑）则忽略——删除优先；本地不存在则插入；存在则 LWW
    private func upsert(_ s: EntrySnapshot, into outcome: inout MergeOutcome) throws {
        if try tombstone(s.id, kind: .entry) != nil { return }
        if let local = try entry(s.id) {
            guard Self.isNewer(s, than: local.snapshot()) else { return }
            local.apply(s)
            outcome.appliedEntries.append(s)
            return
        }
        context.insert(Entry(snapshot: s))
        outcome.appliedEntries.append(s)
        // 可能已有先到的复习日志，新插入的条目需要重放
        outcome.affectedEntryIDs.insert(s.id)
    }

    /// delete：记录墓碑（取最大时间），无论本地版本新旧都删除本地条目及其复习日志（删除优先）
    private func delete(entryID: UUID, at deletedAt: Date, into outcome: inout MergeOutcome) throws {
        try recordTombstone(entryID, kind: .entry, at: deletedAt)
        guard let local = try entry(entryID) else { return }
        for log in try logs(of: entryID) { context.delete(log) }
        context.delete(local)
        outcome.deletedEntries += 1
        outcome.affectedEntryIDs.remove(entryID)
    }

    /// review：按 id 去重插入；有 review 墓碑，或条目已被删除时忽略
    private func insertReview(_ s: ReviewLogSnapshot, into outcome: inout MergeOutcome) throws {
        if try log(s.id) != nil { return }
        if try tombstone(s.id, kind: .review) != nil { return }
        if try tombstone(s.entryID, kind: .entry) != nil { return }
        context.insert(ReviewLog(snapshot: s))
        outcome.insertedLogs.append(s)
        outcome.affectedEntryIDs.insert(s.entryID)
    }

    /// review.undo：删除日志、记录 review 墓碑、重放该条目
    private func undoReview(logID: UUID, entryID: UUID, at undoneAt: Date, into outcome: inout MergeOutcome) throws {
        try recordTombstone(logID, kind: .review, at: undoneAt)
        if let existing = try log(logID) {
            context.delete(existing)
            outcome.removedLogs += 1
        }
        outcome.affectedEntryIDs.insert(entryID)
    }

    // MARK: 墓碑

    /// 记录墓碑；已存在时保留较晚的时间
    func recordTombstone(_ targetID: UUID, kind: SyncTombstone.Kind, at date: Date) throws {
        if let existing = try tombstone(targetID, kind: nil) {
            if SyncTime.normalized(date) > SyncTime.normalized(existing.deletedAt) { existing.deletedAt = date }
            return
        }
        context.insert(SyncTombstone(targetID: targetID, kind: kind, deletedAt: date))
    }

    // MARK: LWW

    /// `(updatedAt（毫秒）, originDeviceID, 规范化 JSON)` 字典序比较，大者胜。
    /// 本地条目不记录最后修改的设备，所以平局时用快照的规范化编码兜底，保证各设备选出同一个版本。
    static func isNewer(_ incoming: EntrySnapshot, than local: EntrySnapshot) -> Bool {
        let a = SyncTime.normalized(incoming.updatedAt), b = SyncTime.normalized(local.updatedAt)
        if a != b { return a > b }
        if incoming.originDeviceID != local.originDeviceID { return incoming.originDeviceID > local.originDeviceID }
        // 编码同样只到毫秒，因此同一版本的两份快照编码相同 → 不判为更新
        let x = (try? JSONCoding.encoder.encode(incoming)) ?? Data()
        let y = (try? JSONCoding.encoder.encode(local)) ?? Data()
        return y.lexicographicallyPrecedes(x)
    }

    // MARK: 查询

    private func entry(_ id: UUID) throws -> Entry? {
        var d = FetchDescriptor<Entry>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return try context.fetch(d).first
    }

    private func log(_ id: UUID) throws -> ReviewLog? {
        var d = FetchDescriptor<ReviewLog>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return try context.fetch(d).first
    }

    private func logs(of entryID: UUID) throws -> [ReviewLog] {
        try context.fetch(FetchDescriptor<ReviewLog>(predicate: #Predicate { $0.entryID == entryID }))
    }

    private func tombstone(_ id: UUID, kind: SyncTombstone.Kind?) throws -> SyncTombstone? {
        var d = FetchDescriptor<SyncTombstone>(predicate: #Predicate { $0.targetID == id })
        d.fetchLimit = 1
        guard let t = try context.fetch(d).first else { return nil }
        if let kind, t.kind != kind { return nil }
        return t
    }
}
