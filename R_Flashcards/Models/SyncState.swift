//
//  SyncState.swift
//  R-Flashcards
//
//  同步相关的本地状态与同步事件。
//

import Foundation
import SwiftData

/// 本地变更事件，交给 `SyncEngine.emit`。线上格式（v / id / type / at / device 信封）由 SyncEngine 负责编码。
nonisolated enum SyncEvent: Sendable, Equatable {
    case entryUpsert(EntrySnapshot)
    case entryDelete(entryID: UUID, deletedAt: Date)
    case review(ReviewLogSnapshot)
    /// 撤销一次评分：接收方删除该日志、记录墓碑并重放
    case reviewUndo(logID: UUID, entryID: UUID, undoneAt: Date)
}

/// 待写入同步文件夹的事件（outbox）。`line` 是已编码好的一行 JSON（不含换行符）。
@Model
final class PendingEvent {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var line: Data

    init(id: UUID = UUID(), createdAt: Date = .now, line: Data) {
        self.id = id
        self.createdAt = createdAt
        self.line = line
    }
}

/// 其他设备事件文件的增量读取位置
@Model
final class SyncCursor {
    /// `<deviceID>/<fileName>`
    @Attribute(.unique) var key: String
    var deviceID: String
    var fileName: String
    var byteOffset: Int

    init(deviceID: String, fileName: String, byteOffset: Int = 0) {
        self.key = "\(deviceID)/\(fileName)"
        self.deviceID = deviceID
        self.fileName = fileName
        self.byteOffset = byteOffset
    }
}

/// 墓碑：已删除的词条或已撤销的复习日志。永久保留（每条只有几十字节）：删除优先于任何编辑。
@Model
final class SyncTombstone {
    @Attribute(.unique) var targetID: UUID
    var kindRaw: String
    var deletedAt: Date

    enum Kind: String, Sendable { case entry, review }

    init(targetID: UUID, kind: Kind, deletedAt: Date) {
        self.targetID = targetID
        self.kindRaw = kind.rawValue
        self.deletedAt = deletedAt
    }

    var kind: Kind { Kind(rawValue: kindRaw) ?? .entry }
}

/// App 使用的全部 SwiftData 模型
enum AppSchema {
    static let models: [any PersistentModel.Type] = [
        Entry.self, ReviewLog.self, PendingEvent.self, SyncCursor.self, SyncTombstone.self,
    ]
}
