//
//  SpeechAudioCache.swift
//  R-Flashcards
//
//  云端音频缓存：键 = sha256(engineID|model|voiceID|language|text)。
//  同步文件夹可用时放 `<同步文件夹>/audio/`（两台设备共用，读写经 NSFileCoordinator），否则放本地 Caches。
//

import AVFoundation
import Foundation
import CryptoKit

nonisolated struct SpeechAudioCache: Sendable {
    var localDirectory: URL = SpeechConfig.localCacheDirectory

    static func key(engineID: String, model: String?, voiceID: String, language: Language, text: String) -> String {
        let raw = [engineID, model ?? "", voiceID, language.rawValue, text].joined(separator: "|")
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func key(for request: SpeechRequest) -> String {
        key(engineID: request.profile.engineID, model: request.profile.model,
            voiceID: request.profile.voiceID, language: request.language, text: request.text)
    }

    func directory(syncDirectory: URL?) -> URL { syncDirectory ?? localDirectory }

    func fileURL(forKey key: String, syncDirectory: URL?, fileExtension: String = AppConfig.Speech.audioFileExtension) -> URL {
        directory(syncDirectory: syncDirectory).appending(path: "\(key).\(fileExtension)")
    }

    /// 这个键在各引擎扩展名下的缓存文件位置
    private func candidateURLs(forKey key: String, syncDirectory: URL?) -> [URL] {
        AppConfig.Speech.cachedAudioFileExtensions.map { fileURL(forKey: key, syncDirectory: syncDirectory, fileExtension: $0) }
    }

    /// 命中时返回文件 URL（依次尝试各引擎的扩展名）
    func cachedFile(forKey key: String, syncDirectory: URL?) -> URL? {
        for url in candidateURLs(forKey: key, syncDirectory: syncDirectory) {
            let exists = (try? SpeechFileCoordination.read(url, coordinated: syncDirectory != nil) {
                FileManager.default.fileExists(atPath: $0.path(percentEncoded: false))
            }) ?? false
            if exists { return url }
        }
        return nil
    }

    /// 把临时文件移入缓存。目标已存在且可读（例如另一台设备已写入）时不覆盖，直接丢弃临时文件；已存在但损坏时替换
    @discardableResult
    func store(_ temporaryFile: URL, forKey key: String, syncDirectory: URL?) throws -> URL {
        let ext = temporaryFile.pathExtension.isEmpty ? AppConfig.Speech.audioFileExtension : temporaryFile.pathExtension
        let destination = fileURL(forKey: key, syncDirectory: syncDirectory, fileExtension: ext)
        let fm = FileManager.default
        try SpeechFileCoordination.write(destination, coordinated: syncDirectory != nil) { url in
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: url.path(percentEncoded: false)) {
                if Self.isReadableAudio(url) {
                    try? fm.removeItem(at: temporaryFile)
                    return
                }
                try fm.removeItem(at: url)
            }
            try fm.moveItem(at: temporaryFile, to: url)
        }
        return destination
    }

    /// 删除这个键的全部缓存文件（各扩展名）；失败静默
    func remove(forKey key: String, syncDirectory: URL?) {
        for url in candidateURLs(forKey: key, syncDirectory: syncDirectory) {
            try? SpeechFileCoordination.write(url, coordinated: syncDirectory != nil) { url in
                if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { try FileManager.default.removeItem(at: url) }
            }
        }
    }

    /// 能作为音频打开且非空（用于识别损坏的缓存文件）
    static func isReadableAudio(_ url: URL) -> Bool {
        ((try? AVAudioFile(forReading: url))?.length ?? 0) > 0
    }
}

/// NSFileCoordinator 的同步封装（读写同步文件夹必须协调）
nonisolated enum SpeechFileCoordination {
    static func read<T>(_ url: URL, coordinated: Bool = true, _ body: (URL) throws -> T) throws -> T {
        guard coordinated else { return try body(url) }
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
            result = Result { try body(url) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    static func write(_ url: URL, coordinated: Bool = true, _ body: (URL) throws -> Void) throws {
        guard coordinated else { return try body(url) }
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
            result = Result { try body(url) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        try result.get()
    }
}
