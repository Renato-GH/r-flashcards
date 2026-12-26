//
//  ReviewSessionModel.swift
//  R-Flashcards
//
//  复习页的状态模型（与视图分离以便测试）。规则：
//  - 必须先翻面才能评分：未翻面时 `rate` 不做任何事，按钮与快捷键共用这条路径
//  - 不自动开始复习、不设每日目标、不计连续天数
//  - 进入复习页先显示开始页，点「开始复习」才逐张显示；超过空闲时限、App 退到后台或队列清空后回到开始页
//

import Foundation
import Observation
import SwiftData

/// 卡片正面的形式
nonisolated enum ReviewFront: Equatable, Sendable {
    /// 有原句：原句挖空 + 目标语言释义提示
    case cloze(masked: String, hint: String?)
    /// 无原句（或原句里找不到这个词）：lemma + 发音按钮
    case lemma
}

extension Entry {
    /// 与原句语境匹配的义项优先，否则取第一条
    var primarySense: EntryContent.Sense? {
        guard let senses = content?.senses else { return nil }
        return senses.first(where: \.matchesCapture) ?? senses.first
    }

    var reviewFront: ReviewFront {
        guard let sentence = latestCaptureSentence,
              let masked = Cloze.mask(sentence, forms: clozeForms) else { return .lemma }
        return .cloze(masked: masked, hint: primarySense?.definition)
    }
}

@Observable
final class ReviewSessionModel {
    private let scheduler: any ReviewScheduler
    private let now: () -> Date

    private(set) var queue: [Entry] = []
    private(set) var stats = ReviewStats(dueCount: 0, reviewedToday: 0, retention30d: nil)
    private(set) var isFlipped = false
    private(set) var lastError: String?
    /// 本次会话中的评分，供 ⌘Z 依次撤销
    private var undoStack: [ReviewLog] = []
    /// 撤销后优先展示被撤销的那张卡
    private var pinnedEntryID: UUID?

    /// 是否已点「开始复习」
    private(set) var isStarted = false
    private var lastActivity: Date?
    private let idleTimeout: TimeInterval

    init(scheduler: any ReviewScheduler, now: @escaping () -> Date = { .now },
         idleTimeout: TimeInterval = AppConfig.Review.sessionIdleTimeout) {
        self.idleTimeout = idleTimeout
        self.scheduler = scheduler
        self.now = now
    }

    /// 跳过已被删除的条目（同步合并可能在两次 reload 之间删掉队列里的词条）
    var current: Entry? { queue.first(where: \.isAlive) }
    var canRate: Bool { isStarted && current != nil && isFlipped }
    var canUndo: Bool { !undoStack.isEmpty }

    /// 重新读取队列与统计（进入页面、同步完成后调用）
    func reload() {
        do {
            let date = now()
            var list = try scheduler.dueQueue(now: date)
            if let pinned = pinnedEntryID, let index = list.firstIndex(where: { $0.id == pinned }) {
                list.insert(list.remove(at: index), at: 0)
            }
            let previous = current?.persistentModelID
            queue = list
            stats = try scheduler.stats(now: date)
            if current?.persistentModelID != previous { isFlipped = false }
            // 队列清空：本轮结束，下次有到期词时从开始页进入
            if current == nil { isStarted = false }
            lastError = nil
        } catch {
            lastError = String(describing: error)
        }
    }

    /// 从开始页进入卡片
    func start() {
        guard current != nil else { return }
        isStarted = true
        isFlipped = false
        lastActivity = now()
    }

    /// 结束本轮，回到开始页（App 退到后台时调用）
    func end() {
        isStarted = false
        isFlipped = false
    }

    /// 超过空闲时限没有操作则回到开始页（进入页面、App 回到前台时调用）
    func endIfIdle() {
        guard isStarted, let lastActivity, now().timeIntervalSince(lastActivity) >= idleTimeout else { return }
        end()
    }

    func flip() {
        guard isStarted, current != nil else { return }
        isFlipped = true
        lastActivity = now()
    }

    /// 离开复习页：回到正面，但不算一次操作，不延长空闲计时
    func leave() {
        isFlipped = false
    }

    /// 收起答案，回到正面
    func unflip() {
        isFlipped = false
        lastActivity = now()
    }

    /// 开始页：开始复习；卡片：在正反面之间切换（点卡片 / Space）
    func toggleFlip() {
        if !isStarted { start() } else if isFlipped { unflip() } else { flip() }
    }

    /// 未翻面时无效，返回 false
    @discardableResult
    func rate(_ rating: Rating) -> Bool {
        guard canRate, let entry = current else { return false }
        do {
            let log = try scheduler.record(rating, for: entry, at: now())
            undoStack.append(log)
            pinnedEntryID = nil
            isFlipped = false
            lastActivity = now()
            reload()
            return true
        } catch {
            lastError = String(describing: error)
            return false
        }
    }

    /// 撤销本次会话中最近一次评分（删除日志并重放）
    func undoLast() {
        while let log = undoStack.popLast() {
            // 日志可能已被同步合并删除
            guard log.modelContext != nil, !log.isDeleted else { continue }
            let entryID = log.entryID
            do {
                try scheduler.undo(log, at: now())
                pinnedEntryID = entryID
                isFlipped = false
                reload()
                // 撤销后直接回到被撤销的那张卡（从开始页的菜单撤销也一样）
                start()
            } catch {
                // 失败时放回栈里，可以再试
                undoStack.append(log)
                lastError = String(describing: error)
            }
            return
        }
    }
}
