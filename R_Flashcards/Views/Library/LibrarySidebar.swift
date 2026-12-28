//
//  LibrarySidebar.swift
//  R-Flashcards
//
//  Mac 词条库的左右分栏：左栏宽度可拖动；双击分隔条回到「刚好放下单词」的宽度。
//  系统 NavigationSplitView 不支持双击分隔条，也不能按内容定宽，所以 Mac 上自己实现。
//

import SwiftUI

/// 左栏「刚好放下单词」的宽度：单词 + 语言 + 状态标签（释义一行放不下时截断）
nonisolated enum LibraryFitWidth {
    struct Row: Sendable {
        let lemma: String
        let language: String
        let status: EntryStatusLabel
    }

    /// `measure(text, style)` 返回文字在该样式下的宽度
    static func width(rows: [Row], measure: (String, AppFont) -> CGFloat) -> CGFloat {
        let layout = AppConfig.Layout.self
        let widest = rows.map { row -> CGFloat in
            let chipPadding = row.status.hasChipBackground ? layout.chipHorizontalPadding * 2 : 0
            return measure(row.lemma, .headline) + layout.groupSpacing
                + measure(row.language, .caption) + layout.groupSpacing
                + measure(row.status.text, .caption) + chipPadding
        }.max() ?? 0
        return min(max(widest + layout.libraryRowChrome, layout.libraryListMinWidth), layout.libraryListMaxWidth)
    }
}

extension EntryStatusLabel {
    /// 「生成中」与普通天数不画底色（与 EntryStatusChip 一致）
    nonisolated var hasChipBackground: Bool {
        switch self {
        case .generating: false
        case .due(let days): days == 0
        case .failed, .unverified: true
        }
    }
}

#if os(macOS)
import AppKit

extension LibraryFitWidth {
    /// 按当前界面字号测量文字宽度
    static func measure(base: Double) -> (String, AppFont) -> CGFloat {
        { text, style in
            let font = NSFont.systemFont(ofSize: style.size(base: base), weight: style == .headline ? .semibold : .regular)
            return ceil((text as NSString).size(withAttributes: [.font: font]).width)
        }
    }
}

/// 左栏 + 可拖动分隔条 + 右侧内容
struct LibrarySplit<Sidebar: View, Detail: View>: View {
    /// 0 表示自动（按内容定宽）；拖动后记住手动宽度，双击分隔条回到自动
    @AppStorage("library.sidebarWidth") private var storedWidth: Double = 0
    @State private var dragStart: CGFloat?
    let fitWidth: CGFloat
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let detail: () -> Detail

    private var width: CGFloat {
        storedWidth > 0 ? CGFloat(storedWidth) : fitWidth
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar().frame(width: width)
            divider
            detail().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.appSeparator)
            .frame(width: AppConfig.Layout.cardBorderWidth)
            .frame(width: AppConfig.Layout.splitHandleWidth)
            .contentShape(.rect)
            .pointerStyle(.frameResize(position: .trailing))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStart ?? width
                        dragStart = start
                        let layout = AppConfig.Layout.self
                        storedWidth = Double(min(max(start + value.translation.width, layout.libraryListMinWidth), layout.libraryListMaxWidth))
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .onTapGesture(count: 2) { storedWidth = 0 }
            .help("Drag to resize. Double-click to fit the words")
            .accessibilityLabel("Resize the entry list")
    }
}
#endif
