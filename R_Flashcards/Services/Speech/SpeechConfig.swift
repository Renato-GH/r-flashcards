//
//  SpeechConfig.swift
//  R-Flashcards
//
//  语音模块内部常量与错误类型（对外可调的常量在 AppConfig.Speech）。
//

import Foundation

nonisolated enum SpeechConfig {
    /// StepFun 会把括号内的文字当作语气指令而不朗读，合成前替换成空格
    static let instructionBrackets: Set<Character> = ["(", ")", "（", "）"]
    /// 慢速按钮使用的档位
    static let slowSpeed: PlaybackSpeed = .half
    /// HTTP 错误响应体在错误信息中保留的最大字符数
    static let errorBodyPreviewLength = 200
    /// 成功响应的 Content-Type 若是这些类型，说明返回的不是音频（例如兼容服务用 200 返回 JSON 错误）
    static let nonAudioContentTypes = ["application/json", "text/"]
    /// Realtime 音频编码为 AAC 时的码率
    static let realtimeAACBitRate = 48_000
    /// 本地缓存目录（位于 Caches 下）
    static var localCacheDirectory: URL {
        URL.cachesDirectory.appending(path: AppConfig.Speech.audioFolderName, directoryHint: .isDirectory)
    }
}

nonisolated enum SpeechError: Error, Equatable, Sendable, LocalizedError {
    case missingAPIKey
    case missingConfiguration(String)
    case httpStatus(Int, String)
    case emptyAudio
    case invalidResponse
    case unknownEngine(String)
    case unexpectedOutput
    case timeout
    case service(String)
    /// Realtime 模型读出的内容与原文不一致（对话模型可能回答或翻译，而不是逐字朗读）：不缓存，回退系统语音
    case transcriptMismatch

    var errorDescription: String? {
        switch self {
        case .missingAPIKey: "未设置语音服务的 API Key"
        case .missingConfiguration(let field): "语音配置缺少 \(field)"
        case .httpStatus(let code, _): "语音服务返回 HTTP \(code)"
        case .emptyAudio: "语音服务返回了空音频"
        case .invalidResponse: "语音服务响应无效"
        case .unknownEngine(let id): "未知的语音引擎：\(id)"
        case .unexpectedOutput: "语音引擎输出类型不符"
        case .timeout: "语音服务超时"
        case .service(let message): "语音服务报错：\(message)"
        case .transcriptMismatch: "云端朗读的内容与原文不一致"
        }
    }
}
