//
//  AppStyle.swift
//  R-Flashcards
//
//  界面美化的共用样式。颜色全部来自 Assets.xcassets 颜色集（浅色 / 深色），数值来自 AppConfig.Layout。
//

import SwiftUI

// MARK: - 卡片

extension View {
    /// 白底、细描边、轻阴影的卡片
    func appCard(padding: CGFloat = AppConfig.Layout.cardPadding) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppConfig.Layout.cardCornerRadius)
        return self
            .padding(padding)
            .background(Color.appSurface, in: shape)
            .overlay(shape.strokeBorder(Color.appSeparator, lineWidth: AppConfig.Layout.cardBorderWidth))
            .shadow(color: .black.opacity(AppConfig.Layout.cardShadowOpacity),
                    radius: AppConfig.Layout.cardShadowRadius, y: AppConfig.Layout.cardShadowY)
    }
}

// MARK: - 小标签

/// 行内小标签：词性、语言、状态
struct AppChip: View {
    enum Tone { case neutral, accent, warning, danger, plain }

    let text: String
    var tone: Tone = .neutral

    var body: some View {
        Text(text)
            .appFont(.caption)
            .foregroundStyle(foreground)
            .padding(.horizontal, tone == .plain ? 0 : AppConfig.Layout.chipHorizontalPadding)
            .padding(.vertical, AppConfig.Layout.chipVerticalPadding)
            .background(background, in: .rect(cornerRadius: AppConfig.Layout.chipCornerRadius))
    }

    private var foreground: Color {
        switch tone {
        case .neutral, .plain: .secondary
        case .accent: .appAccent
        case .warning: .warningText
        case .danger: .dangerText
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: .appSurfaceMuted
        case .accent: .accentSoft
        case .warning: .warningFill
        case .danger: .dangerFill
        case .plain: .clear
        }
    }
}

/// Mac 按钮上的快捷键提示（iOS 不显示）
struct AppKeycap: View {
    let key: String

    var body: some View {
        #if os(macOS)
        Text(key)
            .appFont(.caption)
            .padding(.horizontal, AppConfig.Layout.keycapHorizontalPadding)
            .overlay(RoundedRectangle(cornerRadius: AppConfig.Layout.keycapCornerRadius)
                .strokeBorder(.foreground.opacity(AppConfig.Layout.keycapBorderOpacity), lineWidth: AppConfig.Layout.cardBorderWidth))
        #endif
    }
}

// MARK: - 评分按钮

/// 三档评分：浅橙底 / 中性灰 / 实心强调色，亮度递进，不只靠色相区分。
/// 宽度 = max(文字 + 内边距, minWidth)：Mac 按文字定宽、不随窗口拉伸；`fill` 只给 iPhone 底栏用（整宽 / 等分）
struct RateButtonStyle: ButtonStyle {
    let rating: Rating
    var minWidth: CGFloat? = AppConfig.Layout.rateButtonMinWidth
    var fill = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(.headline)
            .foregroundStyle(foreground)
            .padding(.horizontal, AppConfig.Layout.rateButtonHorizontalPadding)
            .frame(minWidth: minWidth, maxWidth: fill ? .infinity : nil, minHeight: AppConfig.Layout.rateButtonMinHeight)
            .background(background, in: .rect(cornerRadius: AppConfig.Layout.rateButtonCornerRadius))
            .contentShape(.rect(cornerRadius: AppConfig.Layout.rateButtonCornerRadius))
            .opacity(configuration.isPressed ? AppConfig.Layout.pressedOpacity : 1)
            .opacity(isEnabled ? 1 : AppConfig.Layout.disabledOpacity)
    }

    private var foreground: Color {
        switch rating {
        case .again: .rateAgainText
        case .hard: .primary
        case .good: .onAccent
        }
    }

    private var background: Color {
        switch rating {
        case .again: .rateAgainFill
        case .hard: .appSurfaceMuted
        case .good: .appAccent
        }
    }
}

// MARK: - 朗读按钮

/// 圆形图标按钮：主按钮（朗读）浅强调色底，次要按钮（慢速、例句）无底色
struct SpeakIconButtonStyle: ButtonStyle {
    var prominent = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .foregroundStyle(prominent ? AnyShapeStyle(Color.appAccent) : AnyShapeStyle(.secondary))
            .padding(AppConfig.Layout.speakButtonPadding)
            .background(prominent ? Color.accentSoft : .clear, in: .circle)
            .contentShape(.circle)
            .opacity(configuration.isPressed ? AppConfig.Layout.pressedOpacity : 1)
            .opacity(isEnabled ? 1 : AppConfig.Layout.disabledOpacity)
    }
}
