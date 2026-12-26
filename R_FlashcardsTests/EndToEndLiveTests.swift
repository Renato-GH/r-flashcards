//
//  EndToEndLiveTests.swift
//  端到端（Mac，真实服务接线）：带原句收词 → 词典 + LLM 生成 → 复习 → 写入同步文件夹 → 另一台设备读到
//  只在 RFC_LIVE_EVAL=1 时运行：`EVAL_ONLY=R_FlashcardsTests/EndToEndLiveTests ./build.sh eval`
//

import Testing
import Foundation
import SwiftData
@testable import R_Flashcards

@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RFC_LIVE_EVAL"] == "1"), .serialized)
struct EndToEndLiveTests {
    /// 用真实实现接线的 AppServices；密钥按变量名从环境读入内存存储（不写 Keychain、不输出）
    private func makeDevice() -> AppServices {
        let env = ProcessInfo.processInfo.environment
        var keys: [String: String] = [:]
        if let v = env["FLASHCARDS_DEEPSEEK_API_KEY"] { keys["llm.deepseek"] = v }
        if let v = env["FLASHCARDS_OPENAI_API_KEY"] { keys["llm.openai"] = v }
        let settings = AppSettings(defaults: UserDefaults(suiteName: "e2e.\(UUID().uuidString)")!)
        return AppServices(container: AppServices.makeContainer(inMemory: true), settings: settings, secrets: InMemorySecretStore(keys))
    }

    @Test func captureGenerateReviewSync() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "e2e-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let mac = makeDevice()
        let macSync = try #require(mac.sync as? FolderSyncEngine)
        try macSync.attachFolder(folder)

        // 1. 带原句收词
        let result = try mac.capture.capture(text: "camere", context: CaptureContext(sentence: "Abbiamo prenotato due camere doppie.", sourceType: .manual))
        guard case .created(let id) = result else { Issue.record("应新建条目"); return }

        // 2. 生成（真实词典 + LLM）
        let queue = try #require(mac.generation as? DefaultGenerationQueue)
        await queue.waitUntilIdle()
        let entry = try #require(try mac.context.fetch(FetchDescriptor<Entry>()).first { $0.id == id })
        #expect(entry.generationStatus == .ready, "生成失败：\(entry.generationError ?? "-")")
        let content = try #require(entry.content)
        #expect(entry.language == .it)
        #expect(entry.lemma.lowercased() == "camera")
        #expect(content.italian?.gender == .feminine)
        #expect(content.provenance.dictionaryGrounded)
        #expect(content.examples.first?.source == .capture)
        #expect(content.senses.contains { $0.matchesCapture })
        print("E2E entry:", entry.lemma, content.pronunciation.syllabification ?? "-", content.pronunciation.source)

        // 3. 复习：原句挖空卡
        #expect(entry.reviewFront != .lemma, "有原句时应为挖空卡")
        let due = try mac.review.dueQueue(now: .now)
        #expect(due.contains { $0.id == id })
        try mac.review.record(.good, for: entry, at: .now)
        #expect(entry.schedule.reps == 1)

        // 4. 同步：写入文件夹，另一台设备读取并重放
        await mac.sync.syncNow()
        let iphone = makeDevice()
        let iphoneSync = try #require(iphone.sync as? FolderSyncEngine)
        try iphoneSync.attachFolder(folder)
        await iphone.sync.syncNow()
        let mirrored = try #require(try iphone.context.fetch(FetchDescriptor<Entry>()).first { $0.id == id })
        // 跨设备按线上格式比较（日期精确到毫秒）
        #expect(try JSONCoding.encoder.encode(mirrored.content) == JSONCoding.encoder.encode(entry.content))
        #expect(mirrored.schedule == entry.schedule)
        #expect(try iphone.context.fetch(FetchDescriptor<ReviewLog>()).count == 1)
    }
}
