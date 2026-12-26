//
//  SyncInterfaces.swift
//  R-Flashcards
//
//  同步服务接口。
//

import Foundation

nonisolated enum SyncFolderStatus: Sendable, Equatable {
    case notConfigured
    case available(URL)
    case unavailable(String)
}

nonisolated struct ImportSummary: Sendable, Equatable {
    var entries: Int
    var reviewLogs: Int
}

@MainActor protocol SyncEngine: AnyObject {
    var folderStatus: SyncFolderStatus { get }
    var lastSyncAt: Date? { get }
    /// 选择同步文件夹并保存安全作用域书签
    func chooseFolder(_ url: URL) throws
    /// 本地变更后调用：把事件插入本地 outbox，**不保存**——放在 `context.commit { … }` 里与改动一起保存；防抖后自动同步
    func emit(_ event: SyncEvent)
    /// 刷写 outbox + 拉取其他设备
    func syncNow() async
    /// 同步文件夹中的 `audio/` 目录（文件夹可用时；已持有安全作用域访问权）。读写仍需 NSFileCoordinator
    func audioDirectory() -> URL?
    /// 冷备份
    func exportJSON() throws -> Data
    @discardableResult func importJSON(_ data: Data) throws -> ImportSummary
}
