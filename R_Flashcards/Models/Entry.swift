//
//  Entry.swift
//  R-Flashcards
//
//  词条。
//
//  持久化约定：枚举与嵌套 Codable 结构存成 rawValue / JSON Data（`*Raw`、`*Data`），
//  对外通过同名计算属性读写。`#Predicate` 中只能使用存储属性（如 `generationStatusRaw`）。
//

import Foundation
import SwiftData

@Model
final class Entry {
    @Attribute(.unique) var id: UUID
    var languageRaw: String
    var lemma: String
    var inputText: String
    var capturesData: Data
    var contentData: Data?
    var generationStatusRaw: String
    var generationError: String?
    var generationAttempts: Int
    var lockedFieldsRaw: [String]

    // 复习状态缓存：只能由 ReviewScheduler 重放写入，见 `applyReplayedSchedule`
    private(set) var due: Date
    private(set) var fsrsStability: Double
    private(set) var fsrsDifficulty: Double
    private(set) var fsrsState: Int
    private(set) var fsrsLearningSteps: Int
    private(set) var fsrsScheduledDays: Double
    private(set) var reps: Int
    private(set) var lapses: Int
    private(set) var lastReviewedAt: Date?

    var createdAt: Date
    var updatedAt: Date
    var originDeviceID: String

    init(
        id: UUID = UUID(),
        language: Language,
        lemma: String,
        inputText: String,
        captures: [CaptureContext] = [],
        originDeviceID: String,
        createdAt: Date = .now
    ) {
        self.id = id
        self.languageRaw = language.rawValue
        self.lemma = lemma
        self.inputText = inputText
        self.capturesData = (try? JSONCoding.encoder.encode(captures)) ?? Data("[]".utf8)
        self.contentData = nil
        self.generationStatusRaw = GenerationStatus.pending.rawValue
        self.generationError = nil
        self.generationAttempts = 0
        self.lockedFieldsRaw = []
        let empty = ScheduleState.new(at: createdAt)
        self.due = empty.due
        self.fsrsStability = empty.stability
        self.fsrsDifficulty = empty.difficulty
        self.fsrsState = empty.state
        self.fsrsLearningSteps = empty.learningSteps
        self.fsrsScheduledDays = empty.scheduledDays
        self.reps = empty.reps
        self.lapses = empty.lapses
        self.lastReviewedAt = empty.lastReviewedAt
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.originDeviceID = originDeviceID
    }
}

// MARK: - 计算属性

extension Entry {
    var language: Language {
        get { Language(rawValue: languageRaw) ?? .en }
        set { languageRaw = newValue.rawValue }
    }

    var generationStatus: GenerationStatus {
        get { GenerationStatus(rawValue: generationStatusRaw) ?? .pending }
        set { generationStatusRaw = newValue.rawValue }
    }

    var captures: [CaptureContext] {
        get { (try? JSONCoding.decoder.decode([CaptureContext].self, from: capturesData)) ?? [] }
        set { capturesData = (try? JSONCoding.encoder.encode(newValue)) ?? capturesData }
    }

    var content: EntryContent? {
        get { contentData.flatMap { try? JSONCoding.decoder.decode(EntryContent.self, from: $0) } }
        set { contentData = newValue.flatMap { try? JSONCoding.encoder.encode($0) } }
    }

    var lockedFields: Set<ContentFieldGroup> {
        get { Set(lockedFieldsRaw.compactMap(ContentFieldGroup.init(rawValue:))) }
        set { lockedFieldsRaw = newValue.map(\.rawValue).sorted() }
    }

    /// 最近一次带原句的收词上下文（复习挖空卡使用）
    var latestCaptureSentence: String? {
        captures.sorted { $0.capturedAt > $1.capturedAt }.first { !($0.sentence ?? "").isBlank }?.sentence
    }

    /// 仍在库中：视图和会话可能还持有已被删除（例如同步合并删除）的对象，访问前先检查
    var isAlive: Bool { modelContext != nil && !isDeleted }
}

// MARK: - 复习状态（只读视图 + 重放写入口）

/// Entry 上缓存的 FSRS 状态。`state` 对应 swift-fsrs `CardState.rawValue`（0 new / 1 learning / 2 review / 3 relearning）。
nonisolated struct ScheduleState: Equatable, Sendable {
    var due: Date
    var stability: Double
    var difficulty: Double
    var state: Int
    var learningSteps: Int
    var scheduledDays: Double
    var reps: Int
    var lapses: Int
    var lastReviewedAt: Date?

    static func new(at date: Date) -> ScheduleState {
        ScheduleState(due: date, stability: 0, difficulty: 0, state: 0, learningSteps: 0, scheduledDays: 0, reps: 0, lapses: 0, lastReviewedAt: nil)
    }
}

extension Entry {
    var schedule: ScheduleState {
        ScheduleState(due: due, stability: fsrsStability, difficulty: fsrsDifficulty, state: fsrsState,
                      learningSteps: fsrsLearningSteps, scheduledDays: fsrsScheduledDays,
                      reps: reps, lapses: lapses, lastReviewedAt: lastReviewedAt)
    }

    /// **只允许 ReviewScheduler 调用**：写入由 ReviewLog 推导出的复习状态。
    func applyReplayedSchedule(_ s: ScheduleState) {
        due = s.due
        fsrsStability = s.stability
        fsrsDifficulty = s.difficulty
        fsrsState = s.state
        fsrsLearningSteps = s.learningSteps
        fsrsScheduledDays = s.scheduledDays
        reps = s.reps
        lapses = s.lapses
        lastReviewedAt = s.lastReviewedAt
    }
}

// MARK: - 同步 / 导出快照（Entry 除 schedule 外的全部字段）

nonisolated struct EntrySnapshot: Codable, Sendable, Equatable {
    var id: UUID
    var language: Language
    var lemma: String
    var inputText: String
    var captures: [CaptureContext]
    var content: EntryContent?
    var generationStatus: GenerationStatus
    var generationError: String?
    var generationAttempts: Int
    var lockedFields: [ContentFieldGroup]
    var createdAt: Date
    var updatedAt: Date
    var originDeviceID: String
}

extension Entry {
    func snapshot() -> EntrySnapshot {
        EntrySnapshot(id: id, language: language, lemma: lemma, inputText: inputText, captures: captures,
                      content: content, generationStatus: generationStatus, generationError: generationError,
                      generationAttempts: generationAttempts, lockedFields: lockedFields.sorted { $0.rawValue < $1.rawValue },
                      createdAt: createdAt, updatedAt: updatedAt, originDeviceID: originDeviceID)
    }

    /// 用快照覆盖本条目的非复习字段（同步合并 / 导入使用；不触碰 schedule）
    func apply(_ s: EntrySnapshot) {
        language = s.language
        lemma = s.lemma
        inputText = s.inputText
        captures = s.captures
        content = s.content
        generationStatus = s.generationStatus
        generationError = s.generationError
        generationAttempts = s.generationAttempts
        lockedFields = Set(s.lockedFields)
        createdAt = s.createdAt
        updatedAt = s.updatedAt
        originDeviceID = s.originDeviceID
    }

    convenience init(snapshot s: EntrySnapshot) {
        self.init(id: s.id, language: s.language, lemma: s.lemma, inputText: s.inputText,
                  captures: s.captures, originDeviceID: s.originDeviceID, createdAt: s.createdAt)
        apply(s)
    }
}

// MARK: - 统一的 JSON 编解码（ISO8601 日期，精确到整数毫秒；键排序以便比较）

nonisolated extension Date {
    /// 线上格式的规范值：四舍五入到整数毫秒。`JSONCoding` 编码 / 解码都经过它，
    /// 因此 `wireNormalized` 是不动点：本机值与另一台设备解码出的值完全相等（FSRS 种子依赖复习时间）。
    var wireNormalized: Date {
        Date(timeIntervalSince1970: (timeIntervalSince1970 * 1000).rounded() / 1000)
    }

    /// `2026-10-10T11:09:13.668Z`
    var wireString: String {
        let ms = Int64((timeIntervalSince1970 * 1000).rounded())
        let seconds = ms.quotientAndRemainder(dividingBy: 1000)
        let whole = seconds.remainder < 0 ? seconds.quotient - 1 : seconds.quotient
        let fraction = seconds.remainder < 0 ? seconds.remainder + 1000 : seconds.remainder
        let base = Date(timeIntervalSince1970: TimeInterval(whole)).formatted(.iso8601)   // yyyy-MM-ddTHH:mm:ssZ
        return base.dropLast() + "." + String(format: "%03lld", fraction) + "Z"
    }

    init?(wireString s: String) {
        guard let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(s))
                ?? (try? Date.ISO8601FormatStyle().parse(s)) else { return nil }
        self = date.wireNormalized
    }
}

nonisolated enum JSONCoding {
    /// 共享实例：配置之后不再修改，JSONEncoder / JSONDecoder 本身可在多线程上并发使用
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(date.wireString)
        }
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            guard let date = Date(wireString: s) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "无效日期：\(s)")
            }
            return date
        }
        return d
    }()
}
