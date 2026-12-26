//
//  ModelContext+Commit.swift
//  R-Flashcards
//
//  一次性写入：执行改动并保存；任何一步失败都回滚本次改动，避免未保存的半成品
//  被之后其他路径的 save() 夹带落盘（例如孤儿复习日志、没有对应同步事件的删除）。
//

import SwiftData

extension ModelContext {
    func commit(_ changes: () throws -> Void) throws {
        do {
            try changes()
            try save()
        } catch {
            rollback()
            throw error
        }
    }
}
