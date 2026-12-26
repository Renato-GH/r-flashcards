//
//  ReviewLog.swift
//  R-Flashcards
//
//  复习日志：只追加，是复习状态的唯一来源。
//  例外：撤销评分会删除日志，并通过 `review.undo` 事件和墓碑传播。
//

import Foundation
import SwiftData

@Model
final class ReviewLog {
    @Attribute(.unique) var id: UUID
    var entryID: UUID
    var ratingRaw: String
    var reviewedAt: Date
    var deviceID: String

    init(id: UUID = UUID(), entryID: UUID, rating: Rating, reviewedAt: Date, deviceID: String) {
        self.id = id
        self.entryID = entryID
        self.ratingRaw = rating.rawValue
        self.reviewedAt = reviewedAt
        self.deviceID = deviceID
    }
}

extension ReviewLog {
    var rating: Rating {
        get { Rating(rawValue: ratingRaw) ?? .again }
        set { ratingRaw = newValue.rawValue }
    }

    func snapshot() -> ReviewLogSnapshot {
        ReviewLogSnapshot(id: id, entryID: entryID, rating: rating, reviewedAt: reviewedAt, deviceID: deviceID)
    }

    convenience init(snapshot s: ReviewLogSnapshot) {
        self.init(id: s.id, entryID: s.entryID, rating: s.rating, reviewedAt: s.reviewedAt, deviceID: s.deviceID)
    }
}

nonisolated struct ReviewLogSnapshot: Codable, Sendable, Equatable, Hashable {
    var id: UUID
    var entryID: UUID
    var rating: Rating
    var reviewedAt: Date
    var deviceID: String
}
