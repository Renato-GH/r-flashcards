//
//  ReviewView.swift
//  R-Flashcards
//
//  复习页。状态与规则在 ReviewSessionModel 中；
//  本视图只负责展示与输入（按钮 + macOS 键盘：Space 翻面，1/2/3 评分，P / ⇧P 朗读，⌘Z 撤销）。
//

import SwiftUI
import SwiftData

struct ReviewView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.scenePhase) private var scenePhase
    @State private var session: ReviewSessionModel?
    /// 合并短时间内的多次保存（批量收词、同步逐个文件提交）为一次刷新
    @State private var pendingReload: Task<Void, Never>?
    @State private var isVisible = false

    var body: some View {
        NavigationStack {
            Group {
                if let session {
                    ReviewSessionView(session: session, speech: services.speech)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Review")
        }
        .task {
            if session == nil { session = ReviewSessionModel(scheduler: services.review) }
            session?.reload()
        }
        .onAppear {
            isVisible = true
            session?.endIfIdle()
            session?.reload()
        }
        .onDisappear { isVisible = false }
        // 生成完成、同步合并、词典补正、删除都会保存上下文：保存后（合并短时间内的多次）刷新队列；
        // 页面不在前台时不刷新，回来时 onAppear 会刷新
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in
            guard isVisible else { return }
            pendingReload?.cancel()
            pendingReload = Task {
                try? await Task.sleep(for: .seconds(AppConfig.Review.reloadDebounce))
                guard !Task.isCancelled else { return }
                session?.reload()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                session?.endIfIdle()
                session?.reload()
            case .background:
                // App 退到后台：本轮结束，回来时从开始页进入
                session?.end()
            default:
                break
            }
        }
    }
}

// MARK: - 会话

private struct ReviewSessionView: View {
    let session: ReviewSessionModel
    let speech: any SpeechPlayer
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if session.current != nil, !session.isStarted {
                // 开始页：不亮出单词，点「开始复习」才逐张显示
                ReviewStartView(stats: session.stats, queue: session.queue, start: session.start)
            } else {
                cards
            }
            if let error = session.lastError {
                Text(error).appFont(.footnote).foregroundStyle(Color.dangerText).padding(.bottom)
            }
        }
        .background(Color.appGround)
        #if os(iOS)
        // iPhone：撤销与收起放在导航栏，底栏只留评分；开始页不显示
        .toolbar {
            if session.isStarted || session.current == nil {
                ToolbarItemGroup(placement: .primaryAction) {
                    if session.isFlipped {
                        Button("Hide Answer", systemImage: "chevron.up") { session.unflip() }
                    }
                    Button("Undo Last Rating", systemImage: "arrow.uturn.backward") { session.undoLast() }
                        .disabled(!session.canUndo)
                }
            }
        }
        #endif
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear {
            focused = true
            session.endIfIdle()
        }
        // 离开复习页时回到正面，并停止朗读；离开不算操作，不延长空闲计时
        .onDisappear {
            session.leave()
            speech.stop()
        }
        // 换到下一张卡：上一张的朗读不再继续
        .onChange(of: session.current?.id) { speech.stop() }
        .onKeyPress(phases: .down, action: handleKey)
        // Mac「复习」菜单通过它执行操作；仅在复习页获得焦点时存在
        .focusedValue(\.reviewActions, ReviewActions(session: session, speak: speakCurrent))
    }

    /// 卡片流程（含队列为空时的空状态）
    @ViewBuilder private var cards: some View {
            ReviewStatsBar(stats: session.stats)
                .padding(.horizontal, AppConfig.Layout.screenPadding)
                .padding(.vertical, AppConfig.Layout.groupSpacing)
            if let entry = session.current {
                ScrollView {
                    ReviewCard(entry: entry, isFlipped: session.isFlipped, speak: speak, toggleFlip: session.toggleFlip)
                        .padding(.horizontal, AppConfig.Layout.screenPadding)
                        .padding(.vertical, AppConfig.Layout.groupSpacing)
                        .frame(maxWidth: AppConfig.Layout.reviewCardMaxWidth)
                        .frame(maxWidth: .infinity)
                        .contentShape(.rect)
                        // 未翻面时点卡片任意处翻面；翻面后只由卡片正面区域收起
                        .onTapGesture { session.flip() }
                }
                .id(entry.id)
            } else {
                AppEmptyState(title: "Nothing to Review", systemImage: "checkmark.circle", description: "New words appear here once they are ready")
                    .frame(maxHeight: .infinity)
            }
            // 复习完最后一张也要能撤销，所以底栏始终显示
            Divider().overlay(Color.appSeparator)
            ReviewControls(session: session)
                .padding(.horizontal, AppConfig.Layout.screenPadding)
                .padding(.vertical, AppConfig.Layout.groupSpacing + AppConfig.Layout.stackSpacing)
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        // 带 ⌘ / ⌃ / ⌥ 的组合键交给菜单与系统
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        if press.key == .space || (press.key == .return && !session.isStarted) {
            session.toggleFlip()   // 开始页上为「开始复习」
            return .handled
        }
        if press.key == .escape, session.isFlipped {
            session.unflip()
            return .handled
        }
        switch press.characters {
        case "1": session.rate(.again)   // 未翻面时 rate 不生效
        case "2": session.rate(.hard)
        case "3": session.rate(.good)
        case "p", "P":
            // 挖空卡未翻面时朗读会泄露答案，忽略
            let slow = press.modifiers.contains(.shift) || press.characters == "P"
            guard speakCurrent(slow: slow) else { return .ignored }
        default:
            return .ignored
        }
        return .handled
    }

    /// 朗读当前词条；挖空卡未翻面时朗读会泄露答案，不播放并返回 false
    @discardableResult
    private func speakCurrent(slow: Bool) -> Bool {
        guard session.isStarted, let entry = session.current, session.isFlipped || entry.reviewFront == .lemma else { return false }
        speak(entry.lemma, entry.language, slow ? ReviewConfig.slowSpeed : ReviewConfig.normalSpeed)
        return true
    }

    private func speak(_ text: String, _ language: Language, _ speed: PlaybackSpeed) {
        Task { await speech.play(text, language: language, speed: speed) }
    }
}

// MARK: - 菜单命令

/// 复习页暴露给 Mac 菜单的操作
struct ReviewActions {
    let session: ReviewSessionModel
    let speak: (_ slow: Bool) -> Bool

    var canSpeak: Bool {
        guard session.isStarted, let entry = session.current else { return false }
        return session.isFlipped || entry.reviewFront == .lemma
    }
}

extension FocusedValues {
    @Entry var reviewActions: ReviewActions?
}

// MARK: - 顶部统计

private struct ReviewStatsBar: View {
    let stats: ReviewStats

    var body: some View {
        // 字号很大或窗口很窄时，进度条换到下一行
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppConfig.Layout.screenPadding) {
                due
                progress
                secondary
            }
            VStack(spacing: AppConfig.Layout.groupSpacing) {
                HStack {
                    due
                    Spacer()
                    secondary
                }
                progress
            }
            // 两行也放不下（英文较长、字号较大）时，每项各占一行
            VStack(alignment: .leading, spacing: AppConfig.Layout.groupSpacing) {
                due
                secondary
                progress
            }
        }
    }

    private var due: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppConfig.Layout.inlineSpacing) {
            Text("\(stats.dueCount)").appFont(.title2, monospacedDigit: true).bold()
            Text("due").foregroundStyle(.secondary)
        }
        .fixedSize()
    }

    private var secondary: some View {
        HStack(spacing: AppConfig.Layout.screenPadding) {
            stat("Done", "\(stats.reviewedToday)")
            stat("30-day retention", stats.retention30d.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—")
        }
        .fixedSize()
    }

    /// 今日进度：今日已复习 ÷（今日已复习 + 待复习）
    private var progress: some View {
        ReviewProgressBar(progress: stats.todayProgress)
            .frame(minWidth: AppConfig.Layout.progressBarMinWidth, maxWidth: .infinity)
    }

    private func stat(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppConfig.Layout.inlineSpacing) {
            Text(title).foregroundStyle(.secondary)
            Text(value).appFont(.headline, monospacedDigit: true)
        }
    }
}

// MARK: - 评分

private struct ReviewControls: View {
    let session: ReviewSessionModel

    var body: some View {
        #if os(macOS)
        HStack(spacing: AppConfig.Layout.groupSpacing) {
            undoButton.fixedSize()
            // 放得下时带快捷键提示与「收起」文字；窗口窄时只留文字，收起改为图标
            ViewThatFits(in: .horizontal) {
                bar(compact: false)
                bar(compact: true)
            }
        }
        #else
        main(compact: true)
        #endif
    }

    private func bar(compact: Bool) -> some View {
        HStack(spacing: AppConfig.Layout.groupSpacing) {
            main(compact: compact).frame(maxWidth: .infinity)
            if session.isFlipped, session.current != nil { unflipButton(compact: compact) }
        }
    }

    private var undoButton: some View {
        Button("Undo Last Rating", systemImage: "arrow.uturn.backward") { session.undoLast() }
            .labelStyle(.iconOnly)
            .keyboardShortcut("z", modifiers: .command)
            .help("Undo Last Rating (⌘Z)")
            .buttonStyle(AppButtonStyle())
            .disabled(!session.canUndo)
    }

    /// 误翻面时可以收回（Esc 由 onKeyPress 处理）
    private func unflipButton(compact: Bool) -> some View {
        Button { session.unflip() } label: {
            if compact {
                Label("Hide Answer", systemImage: "chevron.up").labelStyle(.iconOnly)
            } else {
                KeyedTitle(title: "Hide", key: "Esc", showsKey: true)
            }
        }
        .buttonStyle(AppButtonStyle())
        .help("Hide Answer (Esc)")
        .fixedSize()
    }

    @ViewBuilder private func main(compact: Bool) -> some View {
        if session.current == nil {
            EmptyView()
        } else if session.isFlipped {
            HStack(spacing: AppConfig.Layout.rateButtonSpacing) {
                rateButton(.again, "Forgot", key: "1", compact: compact)
                rateButton(.hard, "Hazy", key: "2", compact: compact)
                rateButton(.good, "Remembered", key: "3", compact: compact)
            }
        } else {
            // 翻面前不显示评分按钮
            Button { session.flip() } label: {
                KeyedTitle(title: "Show Answer", key: "Space", showsKey: !compact)
            }
            .buttonStyle(primaryStyle(compact: compact))
        }
    }

    private func rateButton(_ rating: Rating, _ title: LocalizedStringKey, key: String, compact: Bool) -> some View {
        Button { session.rate(rating) } label: {
            KeyedTitle(title: title, key: key, showsKey: !compact)
        }
        .buttonStyle(rateStyle(rating, compact: compact))
        .disabled(!session.canRate)
    }

    // Mac 按文字定宽（窄窗口的紧凑布局去掉最小宽度）；iPhone 底栏整宽 / 等分
    private func rateStyle(_ rating: Rating, compact: Bool) -> RateButtonStyle {
        #if os(macOS)
        RateButtonStyle(rating: rating, minWidth: compact ? nil : AppConfig.Layout.rateButtonMinWidth)
        #else
        RateButtonStyle(rating: rating, minWidth: nil, fill: true)
        #endif
    }

    private func primaryStyle(compact: Bool) -> RateButtonStyle {
        #if os(macOS)
        RateButtonStyle(rating: .good, minWidth: compact ? nil : AppConfig.Layout.primaryButtonMinWidth)
        #else
        RateButtonStyle(rating: .good, minWidth: nil, fill: true)
        #endif
    }
}

/// 按钮文字 + Mac 快捷键提示，不换行
private struct KeyedTitle: View {
    let title: LocalizedStringKey
    let key: String
    let showsKey: Bool

    var body: some View {
        HStack(spacing: AppConfig.Layout.inlineSpacing) {
            Text(title)
            if showsKey { AppKeycap(key: key) }
        }
        .lineLimit(1)
        .fixedSize()
    }
}

// MARK: - 开始页

/// 进入复习页先看到概况，不亮出单词；点「开始复习」（Mac 也可按 Space / Return）才逐张显示
private struct ReviewStartView: View {
    let stats: ReviewStats
    let queue: [Entry]
    let start: () -> Void

    var body: some View {
        VStack(spacing: AppConfig.Layout.screenPadding) {
            Spacer(minLength: 0)
            VStack(spacing: AppConfig.Layout.cardPadding) {
                VStack(spacing: AppConfig.Layout.lineSpacing) {
                    Text("\(stats.dueCount)")
                        .appFont(.largeTitle, monospacedDigit: true)
                        .fontWeight(.bold)
                    Text("due for review").foregroundStyle(.secondary)
                }
                VStack(spacing: AppConfig.Layout.groupSpacing) {
                    ReviewProgressBar(progress: stats.todayProgress)
                    HStack {
                        stat("Done today", "\(stats.reviewedToday)")
                        Spacer()
                        stat("30-day retention", stats.retention30d.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—")
                    }
                    .appFont(.callout)
                }
                if languageCounts.count > 1 {
                    HStack(spacing: AppConfig.Layout.groupSpacing) {
                        ForEach(languageCounts, id: \.0) { language, count in
                            AppChip(text: "\(language.localizedName) \(count)")
                        }
                    }
                }
                #if os(macOS)
                startButton
                #endif
            }
            .frame(maxWidth: AppConfig.Layout.reviewStartCardWidth)
            .appCard(padding: AppConfig.Layout.screenPadding + AppConfig.Layout.groupSpacing)
            Spacer(minLength: 0)
            #if os(iOS)
            startButton
            #endif
        }
        .padding(AppConfig.Layout.screenPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Mac 按文字定宽；iPhone 底部整宽
    private var startButton: some View {
        Button(action: start) {
            HStack(spacing: AppConfig.Layout.inlineSpacing) {
                Text("Start Review")
                AppKeycap(key: "Space")
            }
            .lineLimit(1)
        }
        #if os(macOS)
        .buttonStyle(RateButtonStyle(rating: .good, minWidth: AppConfig.Layout.primaryButtonMinWidth))
        #else
        .buttonStyle(RateButtonStyle(rating: .good, minWidth: nil, fill: true))
        #endif
    }

    /// 待复习词按语言计数（只有一种语言时不显示）
    private var languageCounts: [(Language, Int)] {
        Language.allCases.compactMap { language in
            let count = queue.filter { $0.isAlive && $0.language == language }.count
            return count > 0 ? (language, count) : nil
        }
    }

    private func stat(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack(spacing: AppConfig.Layout.inlineSpacing) {
            Text(title).foregroundStyle(.secondary)
            Text(value).bold().monospacedDigit()
        }
    }
}

/// 今日进度条（统计栏与开始页共用）
struct ReviewProgressBar: View {
    let progress: Double?

    var body: some View {
        Capsule()
            .fill(Color.appSeparator)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(Color.appAccent).frame(width: proxy.size.width * (progress ?? 0))
                }
            }
            .frame(height: AppConfig.Layout.progressBarHeight)
            .accessibilityElement()
            .accessibilityLabel("Today’s progress")
            .accessibilityValue((progress ?? 0).formatted(.percent.precision(.fractionLength(0))))
    }
}
