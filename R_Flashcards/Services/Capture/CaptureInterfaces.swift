//
//  CaptureInterfaces.swift
//  R-Flashcards
//
//  收词服务接口。
//

import Foundation

nonisolated enum CaptureResult: Sendable, Equatable {
    case created(UUID)
    /// 已存在，只追加了 capture
    case merged(UUID)

    var entryID: UUID {
        switch self {
        case .created(let id), .merged(let id): id
        }
    }
}

/// 也直接作为 App Intent 的错误抛出（对话里显示 `errorDescription`）
nonisolated enum CaptureError: LocalizedError, CustomLocalizedStringResourceConvertible, Sendable, Equatable {
    case emptyInput
    /// 超过 AppConfig.Capture 的长度上限（多半是误选了整段文字）
    case inputTooLong
    case sentenceTooLong

    var errorDescription: String? {
        switch self {
        case .emptyInput: String(localized: "There is no text to add")
        case .inputTooLong: String(localized: "The text is too long (up to \(AppConfig.Capture.maxInputLength) characters). Select just one word or phrase")
        case .sentenceTooLong: String(localized: "The sentence is too long (up to \(String(AppConfig.Capture.maxSentenceLength)) characters)")
        }
    }

    var localizedStringResource: LocalizedStringResource { "\(errorDescription ?? "")" }
}

@MainActor protocol CaptureService: AnyObject {
    /// 接收 → 去重 / 入库 → 返回；不做耗时操作
    @discardableResult func capture(text: String, context: CaptureContext) throws -> CaptureResult
}
