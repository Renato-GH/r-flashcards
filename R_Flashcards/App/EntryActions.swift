//
//  EntryActions.swift
//  R-Flashcards
//
//  界面触发的词条变更：删除、用户编辑（加锁 / 解除锁定）。每个变更都发出同步事件，
//  并与事件一起一次性保存（失败时整体回滚）。
//

import Foundation
import SwiftData

@MainActor
struct EntryActions {
    let context: ModelContext
    let sync: any SyncEngine

    init(services: AppServices) {
        context = services.context
        sync = services.sync
    }

    init(context: ModelContext, sync: any SyncEngine) {
        self.context = context
        self.sync = sync
    }

    /// 删除词条及其复习日志，记录墓碑并发出 `entry.delete`（生成去重的合并删除也走这里）
    func delete(_ entry: Entry, at date: Date = .now) throws {
        let id = entry.id
        try context.commit {
            try context.fetch(FetchDescriptor<ReviewLog>(predicate: #Predicate { $0.entryID == id })).forEach(context.delete)
            context.delete(entry)
            try SyncMerger(context: context).recordTombstone(id, kind: .entry, at: date)
            sync.emit(.entryDelete(entryID: id, deletedAt: date))
        }
    }

    /// 保存用户编辑：只把改动过的字段组合并进**当前**内容（编辑期间后台补正 / 再生成 / 同步带来的其他字段不被回退），
    /// 校验通过后一次性写入；改动过的组加入 lockedFields，`unlocking` 中未改动的组解除锁定。没有任何变化时不写入。
    func saveEdit(_ entry: Entry, content edited: EntryContent, editedGroups: Set<ContentFieldGroup>,
                  unlocking: Set<ContentFieldGroup> = [], at date: Date = .now) throws {
        let unlock = unlocking.subtracting(editedGroups).intersection(entry.lockedFields)
        guard !editedGroups.isEmpty || !unlock.isEmpty else { return }
        let current = entry.content ?? edited
        var content = current.replacing(with: edited, preserving: Set(ContentFieldGroup.allCases).subtracting(editedGroups))
        content.provenance = current.provenance
        // 手改过的发音不再是某本词典的原文
        if editedGroups.contains(.pronunciation) { content.pronunciation.dictionaryName = nil }
        try content.validate(language: entry.language)
        try context.commit {
            entry.content = content
            entry.lockedFields = entry.lockedFields.union(editedGroups).subtracting(unlock)
            entry.updatedAt = date
            sync.emit(.entryUpsert(entry.snapshot()))
        }
    }
}
