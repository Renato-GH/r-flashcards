//
//  AppControls.swift
//  R-Flashcards
//
//  macOS 原生按钮与下拉框（NSButton / NSPopUpButton）不读 SwiftUI 字体，文字始终是系统小号。
//  这里用自定义按钮样式与基于 Menu 的下拉框代替，文字随设置字号缩放；iOS 保持系统控件。
//

import SwiftUI

/// 文字随设置字号缩放的按钮样式
struct AppButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(.body)
            .padding(.horizontal, AppConfig.Layout.buttonHorizontalPadding)
            .padding(.vertical, AppConfig.Layout.buttonVerticalPadding)
            .foregroundStyle(prominent ? AnyShapeStyle(Color.prominentButtonText) : AnyShapeStyle(.primary))
            .background(prominent ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.tertiary),
                        in: .rect(cornerRadius: AppConfig.Layout.buttonCornerRadius))
            .contentShape(.rect(cornerRadius: AppConfig.Layout.buttonCornerRadius))
            .opacity(configuration.isPressed ? AppConfig.Layout.pressedOpacity : 1)
            .opacity(isEnabled ? 1 : AppConfig.Layout.disabledOpacity)
    }
}

private extension Color {
    /// 强调色背景上的文字颜色（系统语义色）
    static var prominentButtonText: Color {
        #if os(macOS)
        Color(nsColor: .alternateSelectedControlTextColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
}

/// 下拉选择：macOS 用 Menu + 自定义按钮样式显示当前值（字号可调），iOS 用系统 Picker
struct AppPicker<Value: Hashable, Options: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    /// 当前选中项的显示文字
    let current: String
    @ViewBuilder let options: () -> Options

    init(_ title: LocalizedStringKey, selection: Binding<Value>, current: String, @ViewBuilder options: @escaping () -> Options) {
        self.title = title
        self._selection = selection
        self.current = current
        self.options = options
    }

    var body: some View {
        #if os(macOS)
        LabeledContent(title) {
            Menu {
                Picker(title, selection: $selection, content: options)
                    .pickerStyle(.inline)
                    .labelsHidden()
            } label: {
                Label(current, systemImage: "chevron.up.chevron.down")
                    .labelStyle(TrailingIconLabelStyle())
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(AppButtonStyle())
            .fixedSize()
        }
        #else
        Picker(title, selection: $selection, content: options)
        #endif
    }
}

/// 可展开的分组：macOS 的 DisclosureGroup 只有左侧小箭头能点，这里让整行标题都可点击展开；
/// 标题里的开关、按钮仍然优先响应自己的点击。iOS 系统控件本身整行可点，保持原样
struct AppDisclosureGroup<Label: View, Content: View>: View {
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Label
    @State private var expanded = false

    init(@ViewBuilder content: @escaping () -> Content, @ViewBuilder label: @escaping () -> Label) {
        self.content = content
        self.label = label
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded, content: content) {
            #if os(macOS)
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture { withAnimation { expanded.toggle() } }
            #else
            label()
            #endif
        }
    }
}

extension AppDisclosureGroup where Label == Text {
    init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.init(content: content) { Text(title) }
    }
}

/// 文字在前、图标在后
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: AppConfig.Layout.buttonIconSpacing) {
            configuration.title
            configuration.icon.imageScale(.small).foregroundStyle(.secondary)
        }
    }
}

extension View {
    /// 屏幕根视图统一调用：正文字号 + macOS 控件尺寸与按钮样式
    func appScreen() -> some View {
        // 品牌强调色：macOS 的 AccentColor 会被系统强调色覆盖，这里显式指定
        // 日期、相对时间跟随界面语言，不跟随系统语言
        appFont(.body).appControlSize().tint(Color.appAccent)
            .environment(\.locale, AppConfig.Display.locale)
            #if os(macOS)
            .buttonStyle(AppButtonStyle())
            #endif
    }
}

/// 空状态（标题与说明随设置字号缩放：List 内容不继承环境字体）
struct AppEmptyState: View {
    let title: LocalizedStringKey
    let systemImage: String
    let description: LocalizedStringKey

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage).appFont(.title3)
        } description: {
            Text(description).appFont(.body)
        }
    }
}

extension Binding where Value == Bool {
    /// 「可选值存在」的开关：给 alert / confirmationDialog 用，关闭时把值置 nil
    init<Wrapped>(isPresent value: Binding<Wrapped?>) {
        self.init(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}

extension Binding where Value == String {
    /// 可选文字的输入框：空白视为 nil
    init(nonBlank value: Binding<String?>) {
        self.init(get: { value.wrappedValue ?? "" }, set: { value.wrappedValue = $0.isBlank ? nil : $0 })
    }

    /// URL 输入框：输入到一半（还不是带 scheme 的地址）时不覆盖；清空则为 nil
    init(url value: Binding<URL?>) {
        self.init(get: { value.wrappedValue?.absoluteString ?? "" }, set: {
            if $0.isBlank { value.wrappedValue = nil }
            else if let url = URL(string: $0), url.scheme != nil { value.wrappedValue = url }
        })
    }
}
