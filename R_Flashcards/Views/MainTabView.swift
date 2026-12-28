//
//  MainTabView.swift
//  R-Flashcards
//
//  Tab：词条库 / 复习 / 设置
//

import SwiftUI

struct MainTabView: View {
    @Environment(AppServices.self) private var services
    /// 本窗口的快速添加面板
    @State private var isQuickAddPresented = false

    var body: some View {
        let quickAdd = QuickAddAction { isQuickAddPresented = true }
        TabView {
            Tab("Library", systemImage: "text.book.closed") {
                EntryListView().appScreen()
            }
            Tab("Review", systemImage: "rectangle.on.rectangle.angled") {
                ReviewView().appScreen()
            }
            Tab("Settings", systemImage: "gear") {
                SettingsView().appScreen()
            }
        }
        .sheet(isPresented: $isQuickAddPresented) {
            QuickAddView().appScreen()
        }
        .alert("Database Rebuilt", isPresented: Binding(get: { services.storeSetAsideNotice != nil },
                                                    set: { if !$0 { services.dismissStoreSetAsideNotice() } }),
               presenting: services.storeSetAsideNotice) { _ in
            Button("OK") { services.dismissStoreSetAsideNotice() }
        } message: { Text($0) }
        .environment(\.quickAdd, quickAdd)
        .focusedSceneValue(\.quickAdd, quickAdd)
    }
}
