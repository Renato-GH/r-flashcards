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
            Tab("词条库", systemImage: "text.book.closed") {
                EntryListView().appScreen()
            }
            Tab("复习", systemImage: "rectangle.on.rectangle.angled") {
                ReviewView().appScreen()
            }
            Tab("设置", systemImage: "gear") {
                SettingsView().appScreen()
            }
        }
        .sheet(isPresented: $isQuickAddPresented) {
            QuickAddView().appScreen()
        }
        .alert("已重建数据库", isPresented: Binding(get: { services.storeSetAsideNotice != nil },
                                                    set: { if !$0 { services.dismissStoreSetAsideNotice() } }),
               presenting: services.storeSetAsideNotice) { _ in
            Button("好") { services.dismissStoreSetAsideNotice() }
        } message: { Text($0) }
        .environment(\.quickAdd, quickAdd)
        .focusedSceneValue(\.quickAdd, quickAdd)
    }
}
