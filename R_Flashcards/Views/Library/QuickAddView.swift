//
//  QuickAddView.swift
//  R-Flashcards
//
//  App 内快速添加：词 + 原句（可选）+ 来源标题（可选）
//

import SwiftUI

struct QuickAddView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var sentence = ""
    @State private var sourceTitle = ""
    @State private var errorMessage: String?
    /// 已存在时的提示（面板不关闭，便于继续添加）
    @State private var infoMessage: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                TextField("词或短语", text: $text)
                    .focused($focused)
                    .onSubmit(add)
                TextField("原句（可选）", text: $sentence, axis: .vertical)
                    .lineLimit(1...4)
                TextField("来源（可选）", text: $sourceTitle)
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(Color.dangerText)
                } else if let infoMessage {
                    Text(infoMessage).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("快速添加")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加", action: add).disabled(text.isBlank)
                }
            }
            .onAppear { focused = true }
        }
        #if os(macOS)
        .frame(minWidth: AppConfig.Layout.sheetMinWidth, minHeight: AppConfig.Layout.sheetMinHeight)
        #endif
    }

    private func add() {
        // 回车提交时按钮的 disabled 不起作用，这里同样拦下空输入
        guard !text.isBlank else { return }
        let context = CaptureContext(sentence: sentence.isBlank ? nil : sentence,
                                     sourceType: .manual,
                                     sourceTitle: sourceTitle.isBlank ? nil : sourceTitle)
        do {
            let result = try services.capture.capture(text: text, context: context)
            errorMessage = nil
            switch result {
            case .created:
                dismiss()
            case .merged:
                infoMessage = CaptureMessages.message(for: result, text: CaptureMatching.cleanedInput(text))
                text = ""
                sentence = ""
                focused = true
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
