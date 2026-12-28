//
//  LibraryFilter.swift
//  R-Flashcards
//
//  词条库筛选与行内「下次复习」标签。纯函数，便于测试。
//

import Foundation

/// 词条库顶部的筛选：全部 / 按语言 / 需处理（生成失败或发音未校验）
nonisolated enum LibraryFilter: Hashable, Sendable {
    case all
    case language(Language)
    case attention

    static let allCases: [LibraryFilter] = [.all] + Language.allCases.map { .language($0) } + [.attention]

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .language(let language): language.localizedName
        case .attention: String(localized: "Needs Attention")
        }
    }

    /// 筛选菜单中的说明（需处理的含义不直观）
    var menuSubtitle: String? {
        self == .attention ? String(localized: "failed or unverified") : nil
    }

    func matches(language: Language, status: GenerationStatus, isPronunciationUnverified: Bool) -> Bool {
        switch self {
        case .all: true
        case .language(let wanted): language == wanted
        case .attention: status == .failed || (status == .ready && isPronunciationUnverified)
        }
    }
}

/// 行内的下次复习时间：今天（含已过期）→「今天」，否则按自然日计「N 天」
nonisolated enum DueLabel {
    static func days(until due: Date, now: Date, calendar: Calendar = .current) -> Int {
        let from = calendar.startOfDay(for: now)
        let to = calendar.startOfDay(for: due)
        return max(calendar.dateComponents([.day], from: from, to: to).day ?? 0, 0)
    }
}

/// 词条库行右侧状态标签的文字与样式：失败 > 生成中 > 发音未校验 > 下次复习
nonisolated enum EntryStatusLabel: Equatable, Sendable {
    case failed, generating, unverified
    case due(days: Int)

    init(status: GenerationStatus, isPronunciationUnverified: Bool, due: Date, now: Date, calendar: Calendar = .current) {
        switch status {
        case .failed: self = .failed
        case .pending, .generating: self = .generating
        case .ready:
            self = isPronunciationUnverified ? .unverified : .due(days: DueLabel.days(until: due, now: now, calendar: calendar))
        }
    }

    var text: String {
        switch self {
        case .failed: String(localized: "Failed")
        case .generating: String(localized: "Generating")
        case .unverified: String(localized: "Unverified")
        case .due(let days): days == 0 ? String(localized: "Today") : String(localized: "\(days) days")
        }
    }
}
