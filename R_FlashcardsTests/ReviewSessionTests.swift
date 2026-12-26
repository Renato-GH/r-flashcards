//
//  ReviewSessionTests.swift
//  复习会话状态模型（必须先翻面才能评分、撤销）
//

import Testing
import Foundation
import SwiftData
@testable import R_Flashcards

@MainActor
struct ReviewSessionTests {
    private let now = Date(timeIntervalSince1970: 1_791_633_600)

    /// 已点「开始复习」的会话（多数用例测的是卡片流程）
    private func makeSession(_ env: ReviewTestEnv) -> ReviewSessionModel {
        let date = now
        let session = ReviewSessionModel(scheduler: env.scheduler, now: { date })
        session.reload()
        session.start()
        return session
    }

    @Test func startPageGatesFlipAndRate() throws {
        let env = ReviewTestEnv()
        try env.entry(createdAt: now - 60)
        let date = now
        let session = ReviewSessionModel(scheduler: env.scheduler, now: { date })
        session.reload()
        #expect(!session.isStarted)
        session.flip()
        #expect(!session.isFlipped)
        #expect(session.rate(.good) == false)
        // Space：开始页上先开始，不直接翻面
        session.toggleFlip()
        #expect(session.isStarted)
        #expect(!session.isFlipped)
        session.toggleFlip()
        #expect(session.isFlipped)
    }

    @Test func idleTimeoutReturnsToStartPage() throws {
        let env = ReviewTestEnv()
        try env.entry(createdAt: now - 60)
        var date = now
        let session = ReviewSessionModel(scheduler: env.scheduler, now: { date }, idleTimeout: 300)
        session.reload()
        session.start()
        session.flip()
        date = now + 299
        session.endIfIdle()
        #expect(session.isStarted)
        date = now + 300
        session.endIfIdle()
        #expect(!session.isStarted)
        #expect(!session.isFlipped)
    }

    @Test func leavingPageDoesNotExtendIdleTimer() throws {
        let env = ReviewTestEnv()
        try env.entry(createdAt: now - 60)
        var date = now
        let session = ReviewSessionModel(scheduler: env.scheduler, now: { date }, idleTimeout: 300)
        session.reload()
        session.start()
        // 来回切 Tab：每次离开都会 leave()，不应刷新计时
        date = now + 200
        session.leave()
        date = now + 300
        session.endIfIdle()
        #expect(!session.isStarted)
    }

    @Test func emptyQueueEndsSessionAndCannotStart() throws {
        let env = ReviewTestEnv()
        try env.entry(createdAt: now - 60)
        let session = makeSession(env)
        session.flip()
        #expect(session.rate(.good))
        #expect(session.current == nil)
        #expect(!session.isStarted)
        session.start()
        #expect(!session.isStarted)
    }

    @Test func undoFromStartPageResumesWithUndoneCard() throws {
        let env = ReviewTestEnv()
        let entry = try env.entry(createdAt: now - 60)
        let session = makeSession(env)
        session.flip()
        #expect(session.rate(.good))
        session.end()
        session.undoLast()
        #expect(session.isStarted)
        #expect(session.current?.id == entry.id)
    }

    @Test func cannotRateBeforeFlip() throws {
        let env = ReviewTestEnv()
        try env.entry(createdAt: now - 60)
        let session = makeSession(env)
        #expect(session.current != nil)
        #expect(!session.canRate)
        for rating in Rating.allCases {
            #expect(session.rate(rating) == false)
        }
        #expect(try env.logs().isEmpty)
        #expect(env.sync.events.isEmpty)
    }

    @Test func flipThenRateRecordsAndAdvances() throws {
        let env = ReviewTestEnv()
        let first = try env.entry("first", createdAt: now - 120)
        let second = try env.entry("second", createdAt: now - 60)
        let session = makeSession(env)
        #expect(session.current?.id == first.id)

        session.flip()
        #expect(session.canRate)
        #expect(session.rate(.good))
        #expect(try env.logs(for: first.id).count == 1)
        // 评分后回到正面，下一张也必须重新翻面
        #expect(!session.isFlipped)
        #expect(session.current?.id == second.id)
        #expect(session.rate(.good) == false)
        #expect(session.stats.reviewedToday == 1)
    }

    /// 翻面可以收回；收回后又不能评分，且不产生任何记录
    @Test func unflipReturnsToFrontWithoutRecording() throws {
        let env = ReviewTestEnv()
        let first = try env.entry(createdAt: now - 60)
        let session = makeSession(env)

        session.toggleFlip()
        #expect(session.isFlipped)
        session.toggleFlip()
        #expect(!session.isFlipped)
        #expect(!session.canRate)

        session.flip()
        session.unflip()
        #expect(session.rate(.good) == false)
        #expect(session.current?.id == first.id)
        #expect(try env.logs().isEmpty)
        #expect(env.sync.events.isEmpty)
    }

    @Test func undoRestoresCardAndRemovesLog() throws {
        let env = ReviewTestEnv()
        let first = try env.entry("first", createdAt: now - 120)
        try env.entry("second", createdAt: now - 60)
        let session = makeSession(env)
        session.flip()
        session.rate(.again)
        #expect(session.canUndo)

        session.undoLast()
        #expect(try env.logs().isEmpty)
        #expect(!session.canUndo)
        #expect(session.current?.id == first.id)
        #expect(!session.isFlipped)
        #expect(first.schedule == .new(at: first.createdAt))
    }

    @Test func emptyQueueIgnoresInput() throws {
        let env = ReviewTestEnv()
        try env.entry(createdAt: now - 60, status: .pending)
        let session = makeSession(env)
        #expect(session.current == nil)
        session.flip()
        #expect(!session.isFlipped)
        #expect(session.rate(.good) == false)
        session.undoLast()
        #expect(session.lastError == nil)
    }
}

struct ReviewStatsProgressTests {
    @Test func todayProgress() {
        #expect(ReviewStats(dueCount: 0, reviewedToday: 0, retention30d: nil).todayProgress == nil)
        #expect(ReviewStats(dueCount: 4, reviewedToday: 0, retention30d: nil).todayProgress == 0)
        #expect(ReviewStats(dueCount: 3, reviewedToday: 1, retention30d: nil).todayProgress == 0.25)
        #expect(ReviewStats(dueCount: 0, reviewedToday: 5, retention30d: nil).todayProgress == 1)
    }
}
