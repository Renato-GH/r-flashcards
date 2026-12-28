//
//  EntryListView.swift
//  R-Flashcards
//
//  词条库：按 createdAt 倒序；搜索 lemma / inputText；筛选（全部 / 语言 / 需处理）；行内状态与下次复习；
//  左滑删除（需确认）；失败条目可重试。
//  Mac：自绘左右分栏（LibrarySplit），左栏默认刚好放下单词，可拖动，双击分隔条复原；
//  iPhone：NavigationSplitView 自动收成推入，添加按钮在右下角。筛选收进搜索框旁的按钮。
//

import SwiftUI
import SwiftData

struct EntryListView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.quickAdd) private var quickAdd
    @Environment(\.appFontSize) private var fontSize
    @Query(sort: \Entry.createdAt, order: .reverse) private var entries: [Entry]
    @State private var searchText = ""
    @State private var filter = LibraryFilter.all
    @State private var selection: UUID?
    @State private var errorMessage: String?
    /// 等待确认删除的词条
    @State private var pendingDelete: Entry?

    private func filtered(_ entries: [Entry]) -> [Entry] {
        let q = searchText.trimmingCharacters(in: .whitespaces)
        return entries.filter { entry in
            guard q.isEmpty || entry.lemma.localizedStandardContains(q) || entry.inputText.localizedStandardContains(q) else { return false }
            guard filter != .all else { return true }
            return filter.matches(language: entry.language, status: entry.generationStatus,
                                  isPronunciationUnverified: entry.content?.pronunciation.source == .llm)
        }
    }

    var body: some View {
        let filtered = filtered(entries)
        content(filtered)
            .alert("Something Went Wrong", isPresented: Binding(isPresent: $errorMessage), presenting: errorMessage) { _ in
                Button("OK") { errorMessage = nil }
            } message: { Text($0) }
            // 确认框开着时条目可能已被同步删除：读属性前先检查 isAlive，否则会崩溃
            .confirmationDialog("Delete “\(pendingDelete.flatMap { $0.isAlive ? $0.lemma : nil } ?? "")”?",
                                isPresented: Binding(isPresent: $pendingDelete),
                                titleVisibility: .visible, presenting: pendingDelete) { entry in
                Button("Delete", role: .destructive) { delete(entry) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This also deletes its review history, on all your synced devices. You can’t undo it.")
            }
    }

    // MARK: 平台布局

    #if os(macOS)
    private func content(_ filtered: [Entry]) -> some View {
        NavigationStack {
            LibrarySplit(fitWidth: fitWidth) {
                list(filtered)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: AppConfig.Layout.inlineSpacing) {
                                searchField
                                filterMenu
                            }
                            activeFilterChip
                        }
                        .padding(.horizontal, AppConfig.Layout.screenPadding / 2)
                        .padding(.vertical, AppConfig.Layout.groupSpacing)
                        .background(.bar)
                    }
            } detail: {
                detail
            }
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add", systemImage: "plus") { quickAdd?() }
                        .buttonStyle(.automatic) // 窗口工具栏保持系统样式
                }
            }
        }
    }

    /// 自动宽度：刚好放下所有单词（随字号变化）
    private var fitWidth: CGFloat {
        let now = Date.now
        let rows = entries.map { entry in
            LibraryFitWidth.Row(lemma: entry.lemma, language: entry.language.rawValue.uppercased(),
                                status: EntryStatusLabel(status: entry.generationStatus,
                                                         isPronunciationUnverified: entry.content?.pronunciation.source == .llm,
                                                         due: entry.schedule.due, now: now))
        }
        return LibraryFitWidth.width(rows: rows, measure: LibraryFitWidth.measure(base: fontSize))
    }

    /// Mac 左栏顶部的搜索框
    private var searchField: some View {
        HStack(spacing: AppConfig.Layout.inlineSpacing) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search", text: $searchText)
                .textFieldStyle(.plain)
            if !searchText.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { searchText = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, AppConfig.Layout.groupSpacing + AppConfig.Layout.stackSpacing)
        .padding(.vertical, AppConfig.Layout.groupSpacing)
        .background(Color.appSurfaceMuted, in: .rect(cornerRadius: AppConfig.Layout.buttonCornerRadius))
    }
    #else
    private func content(_ filtered: [Entry]) -> some View {
        NavigationSplitView {
            list(filtered)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if filter != .all {
                        activeFilterChip
                            .padding(.horizontal, AppConfig.Layout.screenPadding / 2)
                            .padding(.bottom, AppConfig.Layout.groupSpacing)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.bar)
                    }
                }
                .overlay(alignment: .bottomTrailing) { floatingAddButton }
                .searchable(text: $searchText, prompt: "Search")
                .navigationTitle("Library")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { filterMenu }
                }
        } detail: {
            detail
        }
    }

    private var floatingAddButton: some View {
        Button { quickAdd?() } label: {
            Label("Add", systemImage: "plus")
                .labelStyle(.iconOnly)
                .appFont(.title2)
                .fontWeight(.semibold)
                .foregroundStyle(Color.appSurface)
                .frame(width: AppConfig.Layout.floatingButtonSize, height: AppConfig.Layout.floatingButtonSize)
                .background(Color.primary, in: .circle)
                .shadow(color: .black.opacity(AppConfig.Layout.floatingButtonShadowOpacity),
                        radius: AppConfig.Layout.floatingButtonShadowRadius, y: AppConfig.Layout.floatingButtonShadowY)
        }
        .buttonStyle(.plain)
        .padding(AppConfig.Layout.floatingButtonPadding)
    }
    #endif

    // MARK: 共用部分

    private func list(_ filtered: [Entry]) -> some View {
        List(selection: $selection) {
            ForEach(filtered) { entry in
                EntryRow(entry: entry)
                    .tag(entry.id)
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = entry }
                    }
                    .swipeActions(edge: .leading) {
                        if entry.generationStatus == .failed {
                            Button("Retry", systemImage: "arrow.clockwise") { services.generation.retry(entry.id) }
                        }
                    }
                    .contextMenu {
                        if entry.generationStatus == .failed {
                            Button("Retry", systemImage: "arrow.clockwise") { services.generation.retry(entry.id) }
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = entry }
                    }
            }
        }
        .overlay {
            if entries.isEmpty {
                AppEmptyState(title: "No Entries Yet", systemImage: "text.book.closed", description: Self.emptyHint)
            } else if filtered.isEmpty {
                if searchText.isBlank {
                    AppEmptyState(title: "No Matching Entries", systemImage: "line.3.horizontal.decrease", description: "Try another filter")
                } else {
                    ContentUnavailableView.search(text: searchText)
                }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let id = selection, let entry = entries.first(where: { $0.id == id }) {
            EntryDetailView(entry: entry).appScreen()
        } else {
            AppEmptyState(title: "Select an Entry", systemImage: "text.book.closed", description: "Choose one from the list to see its details")
        }
    }

    #if os(macOS)
    private static let emptyHint: LocalizedStringKey = "Click + at the top right to add a word"
    #else
    private static let emptyHint: LocalizedStringKey = "Tap + at the bottom right to add a word"
    #endif

    /// 筛选按钮：有筛选时图标变为实心强调色
    private var filterMenu: some View {
        Menu {
            Picker("Filter", selection: $filter) {
                ForEach(LibraryFilter.allCases, id: \.self) { item in
                    if let subtitle = item.menuSubtitle {
                        Text("\(item.title) (\(subtitle))").tag(item)
                    } else {
                        Text(item.title).tag(item)
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label("Filter", systemImage: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                .labelStyle(.iconOnly)
                .foregroundStyle(filter == .all ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.appAccent))
                .appFont(.title3)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Filter: \(filter.title)")
    }

    /// 当前筛选（非「全部」时显示，点一下清除），让人知道列表被筛过
    @ViewBuilder private var activeFilterChip: some View {
        if filter != .all {
            Button { filter = .all } label: {
                HStack(spacing: AppConfig.Layout.stackSpacing) {
                    Text(filter.title)
                    Image(systemName: "xmark").imageScale(.small)
                }
                .appFont(.callout)
                .foregroundStyle(Color.appAccent)
                .padding(.horizontal, AppConfig.Layout.filterChipHorizontalPadding)
                .padding(.vertical, AppConfig.Layout.filterChipVerticalPadding)
                .background(Color.accentSoft, in: .capsule)
            }
            .buttonStyle(.plain)
            .help("Clear Filter")
            .padding(.top, AppConfig.Layout.groupSpacing)
        }
    }

    private func delete(_ entry: Entry) {
        pendingDelete = nil
        guard entry.isAlive else { return }
        if selection == entry.id { selection = nil }
        do { try EntryActions(services: services).delete(entry) }
        catch { errorMessage = error.localizedDescription }
    }
}

struct EntryRow: View {
    let entry: Entry

    var body: some View {
        // content 是 JSON 解码出来的：每次渲染只解一次
        let content = entry.content
        HStack(spacing: AppConfig.Layout.groupSpacing) {
            VStack(alignment: .leading, spacing: AppConfig.Layout.lineSpacing) {
                HStack(alignment: .firstTextBaseline, spacing: AppConfig.Layout.groupSpacing) {
                    Text(entry.lemma).appFont(.headline).lineLimit(1)
                    Text(entry.language.rawValue.uppercased()).appFont(.caption).foregroundStyle(.secondary)
                }
                if let gloss = content?.senses.first?.glossZh {
                    Text(gloss).appFont(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                } else if entry.generationStatus == .failed, let error = entry.generationError {
                    Text(error).appFont(.subheadline).foregroundStyle(Color.dangerText).lineLimit(1)
                } else if entry.generationStatus != .ready {
                    Text("Generating…").appFont(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            EntryStatusChip(entry: entry, isPronunciationUnverified: content?.pronunciation.source == .llm)
        }
        .padding(.vertical, AppConfig.Layout.stackSpacing)
    }
}

/// 行右侧的状态标签：失败 > 生成中 > 发音未校验 > 下次复习
struct EntryStatusChip: View {
    let entry: Entry
    let isPronunciationUnverified: Bool

    var body: some View {
        let label = EntryStatusLabel(status: entry.generationStatus, isPronunciationUnverified: isPronunciationUnverified,
                                     due: entry.schedule.due, now: .now)
        AppChip(text: label.text, tone: tone(label))
            .fixedSize()
            .help(help(label))
    }

    private func tone(_ label: EntryStatusLabel) -> AppChip.Tone {
        switch label {
        case .failed: .danger
        case .generating: .plain
        case .unverified: .warning
        case .due(let days): days == 0 ? .accent : .plain
        }
    }

    private func help(_ label: EntryStatusLabel) -> String {
        switch label {
        case .failed: entry.generationError ?? String(localized: "Generation failed")
        case .generating: String(localized: "Generating")
        case .unverified: String(localized: "The pronunciation hasn’t been checked against the system dictionary")
        case .due: String(localized: "Next Review")
        }
    }
}
