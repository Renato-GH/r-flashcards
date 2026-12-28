//
//  AppFont.swift
//  R-Flashcards
//
//  语义字体：所有样式都按设置中的基准字号换算，且不小于 AppConfig.Display.minimumFontSize。
//  视图用 `.appFont(.caption)` 代替 `.font(.caption)`；macOS 没有 Dynamic Type，系统 caption 只有 10pt。
//

import SwiftUI

nonisolated enum AppFont: CaseIterable, Sendable {
    case largeTitle, title, title2, title3, headline, body, callout, subheadline, footnote, caption, caption2

    /// 相对基准字号的增量（pt）
    private var offset: Double {
        switch self {
        case .largeTitle: 16
        case .title: 10
        case .title2: 6
        case .title3: 3
        // 次要文字主要靠颜色区分，字号只比正文小一点（灰色小字显得更小）
        case .headline, .body, .callout, .subheadline: 0
        case .footnote, .caption: -1
        case .caption2: -2
        }
    }

    var weight: Font.Weight {
        self == .headline ? .semibold : .regular
    }

    /// 该样式在基准字号下的实际字号，不小于最小字号
    func size(base: Double) -> Double {
        max(base + offset, AppConfig.Display.minimumFontSize)
    }

    func font(base: Double) -> Font {
        .system(size: size(base: base), weight: weight)
    }
}

extension EnvironmentValues {
    /// 界面基准字号（根视图从 AppSettings.fontSize 注入）
    @Entry var appFontSize: Double = AppConfig.Display.defaultFontSize
}

private struct AppFontModifier: ViewModifier {
    @Environment(\.appFontSize) private var base
    let style: AppFont
    let design: Font.Design
    let monospacedDigit: Bool

    func body(content: Content) -> some View {
        var font = Font.system(size: style.size(base: base), weight: style.weight, design: design)
        if monospacedDigit { font = font.monospacedDigit() }
        return content.font(font)
    }
}

extension View {
    /// 使用随设置缩放的语义字体
    func appFont(_ style: AppFont, design: Font.Design = .default, monospacedDigit: Bool = false) -> some View {
        modifier(AppFontModifier(style: style, design: design, monospacedDigit: monospacedDigit))
    }
}

// MARK: - 分区标题 / 页脚
// macOS 的 List / Form 分区标题与页脚不读环境字体，必须显式指定

extension View {
    /// 分区标题字体
    func sectionHeaderFont() -> some View {
        appFont(.headline)
    }

    /// 分区页脚字体
    func sectionFooterFont() -> some View {
        appFont(.callout)
    }

    /// 系统控件（开关、Stepper、展开箭头）在 macOS 上的尺寸：用大号；extraLarge 的开关过大，与文字不协调
    @ViewBuilder
    func appControlSize() -> some View {
        #if os(macOS)
        controlSize(.large)
        #else
        self
        #endif
    }
}

extension Section where Parent == AppSectionHeader, Content: View, Footer == EmptyView {
    /// 带文字标题的分区，标题字号随设置缩放
    init(appHeader title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { AppSectionHeader(title: title) })
    }
}

struct AppSectionHeader: View {
    let title: LocalizedStringKey
    var body: some View { Text(title).sectionHeaderFont() }
}
