//
//  FSRSCalculator.swift
//  R-Flashcards
//
//  对 swift-fsrs 的唯一封装：**整个工程只有本文件 `import FSRS`**。
//  库里的 `Rating` / `ReviewLog` 与本项目同名；本文件中这两个名字始终指本项目的类型
//  （本模块声明优先于导入），库的评分只通过参数位置上的隐式成员（`.again` 等）传入，不直接写类型名。
//  `FSRS` 既是模块名又是类名，表达式中的 `FSRS(parameters:)` 解析为类。
//

import Foundation
import FSRS

/// 纯计算：ScheduleState + 评分 → 下一状态；以及从空卡重放一组评分。无副作用，可在任意线程使用。
nonisolated struct FSRSCalculator: Sendable {
    private let fsrs: FSRS

    init(desiredRetention: Double = AppConfig.Review.desiredRetention,
         enableFuzz: Bool = AppConfig.Review.enableFuzz) {
        fsrs = FSRS(parameters: .init(requestRetention: desiredRetention, w: FSRSDefaults.defaultWv6, enableFuzz: enableFuzz))
    }

    /// 一次评分后的状态。fuzz 种子由复习时间、reps、difficulty×stability 决定，因此结果是确定的。
    func next(_ state: ScheduleState, rating: Rating, at date: Date) throws -> ScheduleState {
        let card = Self.card(from: state)
        let item = switch rating {
        case .again: try fsrs.next(card: card, now: date, grade: .again)
        case .hard: try fsrs.next(card: card, now: date, grade: .hard)
        case .good: try fsrs.next(card: card, now: date, grade: .good)
        }
        return Self.state(from: item.card)
    }

    /// 从 `createdAt` 的空卡开始依次重放；调用方负责排序
    func replay(_ reviews: [(rating: Rating, at: Date)], createdAt: Date) throws -> ScheduleState {
        try reviews.reduce(ScheduleState.new(at: createdAt)) { try next($0, rating: $1.rating, at: $1.at) }
    }

    // MARK: Card ↔ ScheduleState（elapsedDays 由库根据 lastReview 自行计算，不缓存）

    private static func card(from s: ScheduleState) -> Card {
        Card(due: s.due, stability: s.stability, difficulty: s.difficulty, elapsedDays: 0,
             scheduledDays: s.scheduledDays, learningSteps: s.learningSteps, reps: s.reps, lapses: s.lapses,
             state: CardState(rawValue: s.state) ?? .new, lastReview: s.lastReviewedAt)
    }

    private static func state(from c: Card) -> ScheduleState {
        ScheduleState(due: c.due, stability: c.stability, difficulty: c.difficulty, state: c.state.rawValue,
                      learningSteps: c.learningSteps, scheduledDays: c.scheduledDays,
                      reps: c.reps, lapses: c.lapses, lastReviewedAt: c.lastReview)
    }
}
