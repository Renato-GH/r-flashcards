//
//  R_FlashcardsApp.swift
//  R-Flashcards
//

import SwiftUI
import SwiftData

/// 打开当前窗口的快速添加面板。每个窗口各有一份：⌘N 只作用于最前面的窗口（经 FocusedValues），
/// 工具栏的「+」经环境取本窗口的
struct QuickAddAction {
    let present: () -> Void
    func callAsFunction() { present() }
}

extension EnvironmentValues {
    @Entry var quickAdd: QuickAddAction?
}

extension FocusedValues {
    @Entry var quickAdd: QuickAddAction?
}

@main
struct R_FlashcardsApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    #endif
    @State private var services = AppServices.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup(id: AppConfig.mainWindowID) {
            MainTabView()
                .environment(services)
                // 未显式指定样式的文字与表单控件用正文字号；它读取的基准字号由外层的环境值提供，所以要写在 environment 之前
                .appFont(.body)
                .environment(\.appFontSize, services.settings.fontSize)
                // 只执行一次（多个窗口、窗口重开都不会重复启动）；macOS 在 App 启动完成时就已调用
                .task { services.start() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await services.sync.syncNow() } }
                }
        }
        .modelContainer(services.container)
        #if os(macOS)
        .commands {
            AppCommands(settings: services.settings)
        }
        #endif
    }
}

#if os(macOS)
/// 服务菜单与后台工作在启动完成时就开始，不依赖窗口出现（服务菜单可能先于窗口把 App 拉起来）
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppServices.shared.start()
    }
}

/// Mac 菜单命令：⌘N 只给快速添加；字号调整
struct AppCommands: Commands {
    let settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.quickAdd) private var quickAdd

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Quick Add…") { quickAdd?() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(quickAdd == nil)
            Button("New Window") { openWindow(id: AppConfig.mainWindowID) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandGroup(after: .toolbar) {
            Button("Larger Text") { settings.increaseFontSize() }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(!settings.canIncreaseFontSize)
            Button("Smaller Text") { settings.decreaseFontSize() }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(!settings.canDecreaseFontSize)
            Button("Default Text Size") { settings.resetFontSize() }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
        }
        ReviewCommands()
    }
}

/// 「复习」菜单：列出复习页的全部键盘操作，忘了快捷键时打开菜单就能看到
struct ReviewCommands: Commands {
    @FocusedValue(\.reviewActions) private var actions

    var body: some Commands {
        CommandMenu("Review") {
            Button(flipTitle) { actions?.session.toggleFlip() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(actions?.session.current == nil)
            Button("Hide Answer") { actions?.session.unflip() }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(actions?.session.isFlipped != true)
            Divider()
            rateButton("Forgot", .again, key: "1")
            rateButton("Hazy", .hard, key: "2")
            rateButton("Remembered", .good, key: "3")
            Divider()
            Button("Read Aloud") { _ = actions?.speak(false) }
                .keyboardShortcut("p", modifiers: [])
                .disabled(actions?.canSpeak != true)
            Button("Read Slowly (0.5×)") { _ = actions?.speak(true) }
                .keyboardShortcut("p", modifiers: .shift)
                .disabled(actions?.canSpeak != true)
            Divider()
            Button("Refresh") { actions?.session.reload() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(actions == nil)
            Divider()
            // ⌘Z 由复习页底栏的撤销按钮响应，这里不重复注册，避免与「编辑 › 撤销」抢同一个快捷键
            Button("Undo Last Rating (⌘Z)") { actions?.session.undoLast() }
                .disabled(actions?.session.canUndo != true)
        }
    }

    private var flipTitle: String {
        guard let session = actions?.session else { return String(localized: "Show Answer") }
        if !session.isStarted { return String(localized: "Start Review") }
        return session.isFlipped ? String(localized: "Hide Answer") : String(localized: "Show Answer")
    }

    private func rateButton(_ title: LocalizedStringKey, _ rating: Rating, key: KeyEquivalent) -> some View {
        Button(title) { actions?.session.rate(rating) }
            .keyboardShortcut(key, modifiers: [])
            .disabled(actions?.session.canRate != true)
    }
}
#endif
