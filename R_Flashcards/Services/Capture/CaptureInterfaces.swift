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
        case .emptyInput: "没有可添加的文字"
        case .inputTooLong: "文字太长（最多 \(AppConfig.Capture.maxInputLength) 个字符），请只选一个词或短语"
        case .sentenceTooLong: "原句太长（最多 \(AppConfig.Capture.maxSentenceLength) 个字符）"
        }
    }

    var localizedStringResource: LocalizedStringResource { "\(errorDescription ?? "")" }
}

@MainActor protocol CaptureService: AnyObject {
    /// 接收 → 去重 / 入库 → 返回；不做耗时操作
    @discardableResult func capture(text: String, context: CaptureContext) throws -> CaptureResult
}
