//
//  SyncWireEvent.swift
//  R-Flashcards
//
//  同步事件的线上格式：每行一个 JSON，信封字段 v / id / type / at / device + 负载。
//  日期用 JSONCoding（ISO8601 带毫秒），键排序，保证同一事件编码结果稳定。
//

import Foundation

nonisolated struct SyncWireEvent: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        case entryUpsert = "entry.upsert"
        case entryDelete = "entry.delete"
        case review = "review"
        case reviewUndo = "review.undo"
    }

    var v: Int
    var id: UUID
    /// 保留原始字符串：未来版本的未知类型不算坏行，直接跳过
    var type: String
    var at: Date
    var device: String
    var entry: EntrySnapshot?
    var entryID: UUID?
    var log: ReviewLogSnapshot?
    var logID: UUID?

    /// 由本地事件构造。`at`：删除 / 撤销用其发生时间，其他用发出时间
    init(_ event: SyncEvent, id: UUID = UUID(), device: String, emittedAt: Date) {
        self.v = AppConfig.Sync.eventVersion
        self.id = id
        self.device = device
        switch event {
        case .entryUpsert(let s):
            type = Kind.entryUpsert.rawValue; at = emittedAt; entry = s
        case .entryDelete(let entryID, let deletedAt):
            type = Kind.entryDelete.rawValue; at = deletedAt; self.entryID = entryID
        case .review(let log):
            type = Kind.review.rawValue; at = emittedAt; self.log = log
        case .reviewUndo(let logID, let entryID, let undoneAt):
            type = Kind.reviewUndo.rawValue; at = undoneAt; self.logID = logID; self.entryID = entryID
        }
    }

    /// 还原为本地事件；未知类型 / 缺负载 / 更高版本返回 nil
    var event: SyncEvent? {
        guard v <= AppConfig.Sync.eventVersion, let kind = Kind(rawValue: type) else { return nil }
        switch kind {
        case .entryUpsert:
            return entry.map { .entryUpsert($0) }
        case .entryDelete:
            return entryID.map { .entryDelete(entryID: $0, deletedAt: at) }
        case .review:
            return log.map { .review($0) }
        case .reviewUndo:
            guard let logID, let entryID else { return nil }
            return .reviewUndo(logID: logID, entryID: entryID, undoneAt: at)
        }
    }

    /// 一行 JSON（不含换行符；JSONEncoder 会转义字符串中的换行）
    func encodedLine() throws -> Data {
        try JSONCoding.encoder.encode(self)
    }

    static func decode(line: Data) throws -> SyncWireEvent {
        try JSONCoding.decoder.decode(SyncWireEvent.self, from: line)
    }
}

/// 冷备份文件（不含任何密钥）
nonisolated struct SyncBackup: Codable, Sendable, Equatable {
    var format: Int
    var exportedAt: Date
    var entries: [EntrySnapshot]
    var reviewLogs: [ReviewLogSnapshot]
}

nonisolated enum SyncError: Error, Equatable, Sendable, CustomStringConvertible {
    case folderUnavailable(String)
    case incompatibleFormat(Int)
    case unsupportedBackupFormat(Int)
    case bookmarkFailed(String)

    var description: String {
        switch self {
        case .folderUnavailable(let reason): String(localized: "Sync folder unavailable: \(reason)")
        case .incompatibleFormat(let f): String(localized: "This sync folder uses an incompatible format (format = \(String(f)))")
        case .unsupportedBackupFormat(let f): String(localized: "Unsupported backup format (format = \(String(f)))")
        case .bookmarkFailed(let reason): String(localized: "Couldn’t save access to the folder: \(reason)")
        }
    }
}
