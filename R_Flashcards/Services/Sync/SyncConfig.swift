//
//  SyncConfig.swift
//  R-Flashcards
//
//  同步引擎内部常量（对外可调的常量在 AppConfig.Sync）。
//

import Foundation

nonisolated enum SyncConfig {
    /// 事件文件：`events-YYYY-MM.jsonl`（按事件时间的 UTC 年月）
    static let eventFilePrefix = "events-"
    static let eventFileExtension = "jsonl"
    /// 冷备份格式版本
    static let backupFormatVersion = 1
    /// 最后同步时间（UserDefaults key；不含任何密钥）
    static let lastSyncAtDefaultsKey = "sync.lastSyncAt"
    /// 本地库另存重建后置为 true：下次成功同步时连本设备自己的事件文件一起读回
    static let restoreOwnEventsDefaultsKey = "sync.restoreOwnEvents"
    /// 旧系统上 iCloud 占位文件的形式：`.<原文件名>.icloud`
    static let iCloudPlaceholderSuffix = ".icloud"
    static let loggerCategory = "Sync"

    /// 事件时间 → 文件名（UTC 年月）
    static func eventFileName(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%@%04d-%02d.%@", eventFilePrefix, c.year ?? 0, c.month ?? 0, eventFileExtension)
    }

    static func isEventFileName(_ name: String) -> Bool {
        name.hasPrefix(eventFilePrefix) && name.hasSuffix(".\(eventFileExtension)")
    }
}

/// 同步比较用的时间粒度：JSONCoding 只保留到毫秒，比较前先按编码规则规整，
/// 避免同一版本（一边是内存中的 Date，一边是解码出的 Date）因亚毫秒差被判为不同
nonisolated enum SyncTime {
    static func normalized(_ date: Date) -> Date {
        date.wireNormalized
    }
}
