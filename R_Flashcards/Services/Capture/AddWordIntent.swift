//
//  AddWordIntent.swift
//  R-Flashcards
//
//  App Intents 收词入口。在主 App 内实现，不建扩展 target（免费账号）。
//  iOS：快捷指令共享表单（接收文本 → Add to R-Flashcards）；macOS：在「快捷指令」App 中设置全局快捷键。
//

import AppIntents
import Foundation

struct AddWordIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to R-Flashcards"
    static let description = IntentDescription("Adds a word, with its sentence if you like, to R-Flashcards and creates the entry in the background.")
    /// 只做「接收 → 入库 → 返回」，不打开 App
    static let openAppWhenRun = false

    @Parameter(title: "Word or Phrase")
    var text: String

    @Parameter(title: "Original Sentence")
    var context: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$text) to R-Flashcards") {
            \.$context
        }
    }

    init() {}

    init(text: String, context: String? = nil) {
        self.text = text
        self.context = context
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try AddWordIntent.run(text: text, context: context, using: AppServices.shared.capture)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }

    /// perform 的核心逻辑（注入 CaptureService，便于单测）
    @MainActor
    static func run(text: String, context: String?, using service: any CaptureService) throws -> String {
        let cleaned = CaptureMatching.cleanedInput(text)
        let result = try service.capture(text: cleaned, context: CaptureContext(sentence: context, sourceType: .intent))
        return CaptureMessages.message(for: result, text: cleaned)
    }
}

/// 收词结果文案（Intent 对话使用）
nonisolated enum CaptureMessages {
    static func message(for result: CaptureResult, text: String) -> String {
        switch result {
        case .created: String(localized: "Added to R-Flashcards: \(text)")
        case .merged: String(localized: "Already there. Sentence added: \(text)")
        }
    }
}

struct RFlashcardsShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddWordIntent(),
            phrases: [
                "Add to \(.applicationName)",
                "Add a word to \(.applicationName)",
            ],
            shortTitle: "Add to R-Flashcards",
            systemImageName: "text.badge.plus"
        )
    }
}
