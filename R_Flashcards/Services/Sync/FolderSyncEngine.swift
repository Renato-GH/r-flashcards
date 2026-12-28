//
//  FolderSyncEngine.swift
//  R-Flashcards
//
//  同步引擎：用户选定的文件夹 + 各设备只追加的事件日志。
//
//  - emit：只把事件插入本地 outbox（PendingEvent），**不保存**——由调用方与本地改动在同一次 `context.commit` 中保存；
//    永不抛错、永不访问文件夹；防抖后自动 syncNow。墓碑由做删除 / 撤销的一方记录（EntryActions、ReviewScheduler）
//  - syncNow：刷写 outbox → 增量读取其他设备 → 合并 → 重放受影响条目 → 清理墓碑 → 回调
//  - 文件夹读写在后台执行（SyncFolderIO），合并在主线程的 ModelContext 上执行（SyncMerger）
//

import Foundation
import Observation
import OSLog
import SwiftData

@Observable
final class FolderSyncEngine: SyncEngine {
    /// 防抖等待；测试可注入立即返回或永不返回的实现
    typealias Sleep = @Sendable (TimeInterval) async throws -> Void

    private(set) var folderStatus: SyncFolderStatus = .notConfigured
    private(set) var lastSyncAt: Date?
    /// 最近一次同步的错误（设置页可显示）；成功后清空
    private(set) var lastError: String?
    /// 最近一次同步跳过的坏行数（已记录日志，不阻断）
    private(set) var lastSkippedLineCount = 0
    /// 最近一次同步中，因含有更新版本 App 写出的事件而暂停读取的文件数（升级后从停下的位置继续）
    private(set) var lastBlockedFileCount = 0

    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let review: () -> any ReviewScheduler
    @ObservationIgnored private let onSyncCompleted: @MainActor () async -> Void
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let logger = Logger(subsystem: AppConfig.bundleID, category: SyncConfig.loggerCategory)

    /// 当前持有安全作用域访问权的根目录（引擎生命周期内保持）
    @ObservationIgnored private var root: URL?
    @ObservationIgnored private var scopedRoot: URL?
    @ObservationIgnored private var lastOutboxStamp: Date?
    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored private var needsAnotherPass = false
    /// 防抖中的同步任务（测试可等待）
    @ObservationIgnored private(set) var debounceTask: Task<Void, Never>?

    init(
        context: ModelContext,
        settings: AppSettings,
        review: @escaping () -> any ReviewScheduler,
        onSyncCompleted: @escaping @MainActor () async -> Void = {},
        now: @escaping () -> Date = { .now },
        sleep: @escaping Sleep = { try await Task.sleep(for: .seconds($0)) },
        defaults: UserDefaults = .standard
    ) {
        self.context = context
        self.settings = settings
        self.review = review
        self.onSyncCompleted = onSyncCompleted
        self.now = now
        self.sleep = sleep
        self.defaults = defaults
        self.lastSyncAt = defaults.object(forKey: SyncConfig.lastSyncAtDefaultsKey) as? Date
        restoreBookmark()
    }

    isolated deinit {
        debounceTask?.cancel()
        scopedRoot?.stopAccessingSecurityScopedResource()
    }

    // MARK: 文件夹

    #if os(macOS)
    private static let bookmarkCreation: URL.BookmarkCreationOptions = [.withSecurityScope]
    private static let bookmarkResolution: URL.BookmarkResolutionOptions = [.withSecurityScope]
    #else
    private static let bookmarkCreation: URL.BookmarkCreationOptions = []
    private static let bookmarkResolution: URL.BookmarkResolutionOptions = []
    #endif

    func chooseFolder(_ url: URL) throws {
        // 换到另一个文件夹：旧游标对新文件夹无意义，本机历史也要重新写进新文件夹
        let isSwitching = settings.syncFolderBookmark != nil
            && root?.standardizedFileURL.path != url.standardizedFileURL.path
        let accessing = url.startAccessingSecurityScopedResource()
        do {
            let bookmark: Data
            do {
                bookmark = try url.bookmarkData(options: Self.bookmarkCreation, includingResourceValuesForKeys: nil, relativeTo: nil)
            } catch {
                throw SyncError.bookmarkFailed(error.localizedDescription)
            }
            try attachFolder(url)
            settings.syncFolderBookmark = bookmark
        } catch {
            if accessing { url.stopAccessingSecurityScopedResource() }
            throw error
        }
        adoptScope(url, accessing: accessing)
        if isSwitching { try reseedForNewFolder() }
    }

    /// 重置全部游标，并把本机的全部条目、复习日志与删除记录重新放进 outbox（合并是幂等的，重复无害）
    func reseedForNewFolder() throws {
        try context.delete(model: SyncCursor.self)
        let entries = try context.fetch(FetchDescriptor<Entry>(sortBy: [SortDescriptor(\.createdAt)]))
        let logs = try context.fetch(FetchDescriptor<ReviewLog>(sortBy: [SortDescriptor(\.reviewedAt)]))
        let entryKind = SyncTombstone.Kind.entry.rawValue
        let tombstones = try context.fetch(FetchDescriptor<SyncTombstone>(predicate: #Predicate { $0.kindRaw == entryKind }))
        try context.commit {
            enqueue(entries.map { .entryUpsert($0.snapshot()) }
                    + logs.map { .review($0.snapshot()) }
                    + tombstones.map { .entryDelete(entryID: $0.targetID, deletedAt: $0.deletedAt) })
        }
    }

    /// 使用已获得访问权的文件夹：校验 / 写入 manifest 与本设备 device.json。
    /// `chooseFolder` 和书签恢复都走这里；测试直接传临时目录（不需要书签）。
    func attachFolder(_ url: URL) throws {
        let io = SyncFolderIO(root: url)
        try io.checkReachable()
        try io.ensureManifest()
        try io.writeDeviceInfo(deviceID: settings.deviceID, info: deviceInfo)
        root = url
        folderStatus = .available(url)
    }

    /// 切换持有的安全作用域访问权（旧的释放）
    private func adoptScope(_ url: URL, accessing: Bool) {
        // 每次 start 都对应一次 stop：先释放旧的，再记住新的
        scopedRoot?.stopAccessingSecurityScopedResource()
        scopedRoot = accessing ? url : nil
    }

    func audioDirectory() -> URL? {
        guard let root, case .available = folderStatus else { return nil }
        // 只算路径，不在这里建目录：这个方法在主线程上被调用，iCloud 文件夹在网络故障时
        // 文件操作可能长时间不返回。目录由 SpeechAudioCache.store 写入时在后台创建；
        // 缓存查找 / 删除对不存在的目录本来就是空操作
        return SyncFolderIO(root: root).audioDirectory
    }

    private var deviceInfo: SyncFolderIO.DeviceInfo {
        .init(name: settings.deviceName, platform: settings.platformName)
    }

    /// 启动时解析书签；stale 时重建；失败只标记 unavailable，不影响收词与复习
    private func restoreBookmark() {
        guard let data = settings.syncFolderBookmark else { return }
        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: Self.bookmarkResolution, relativeTo: nil, bookmarkDataIsStale: &stale)
            let accessing = url.startAccessingSecurityScopedResource()
            if stale, let fresh = try? url.bookmarkData(options: Self.bookmarkCreation, includingResourceValuesForKeys: nil, relativeTo: nil) {
                settings.syncFolderBookmark = fresh
            }
            adoptScope(url, accessing: accessing)
            // 先记住根目录：即使现在不可用，之后 syncNow 也会重新检查并补写 manifest / device.json
            root = url
            do {
                try attachFolder(url)
            } catch {
                folderStatus = .unavailable(String(describing: error))
            }
        } catch {
            folderStatus = .unavailable(String(localized: "Couldn’t open the saved folder: \(error.localizedDescription)"))
            logger.error("书签解析失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: emit（outbox）

    func emit(_ event: SyncEvent) {
        enqueue([event])
    }

    /// 把事件插入 outbox（不保存），之后防抖同步
    private func enqueue(_ events: [SyncEvent]) {
        guard !events.isEmpty else { return }
        let emittedAt = now()
        for event in events {
            do {
                let line = try SyncWireEvent(event, device: settings.deviceID, emittedAt: emittedAt).encodedLine()
                context.insert(PendingEvent(createdAt: nextOutboxStamp(emittedAt), line: line))
            } catch {
                logger.error("编码同步事件失败：\(error.localizedDescription, privacy: .public)")
            }
        }
        scheduleDebouncedSync()
    }

    /// outbox 排序键：严格递增，保证同一毫秒内发出的事件按发出顺序写入
    private func nextOutboxStamp(_ date: Date) -> Date {
        var stamp = date
        if let last = lastOutboxStamp ?? (try? latestPendingStamp()), stamp <= last {
            stamp = last.addingTimeInterval(0.001)
        }
        lastOutboxStamp = stamp
        return stamp
    }

    private func latestPendingStamp() throws -> Date? {
        var d = FetchDescriptor<PendingEvent>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        d.fetchLimit = 1
        return try context.fetch(d).first?.createdAt
    }

    private func scheduleDebouncedSync() {
        debounceTask?.cancel()
        let sleep = self.sleep
        debounceTask = Task { [weak self] in
            do { try await sleep(AppConfig.Sync.debounce) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    // MARK: syncNow

    func syncNow() async {
        if isSyncing { needsAnotherPass = true; return }
        isSyncing = true
        defer { isSyncing = false }
        repeat {
            needsAnotherPass = false
            await runPass()
        } while needsAnotherPass
    }

    private func runPass() async {
        guard let root else {
            folderStatus = .notConfigured
            return
        }
        let io = SyncFolderIO(root: root)
        let deviceID = settings.deviceID
        let info = deviceInfo
        do {
            // 可用性检查，并在文件夹恢复后补写 manifest / device.json
            try await Self.background {
                try io.checkReachable()
                try io.ensureManifest()
                try io.writeDeviceInfo(deviceID: deviceID, info: info)
            }
            folderStatus = .available(root)
            try await flushOutbox(io: io)
            try await pull(io: io)
            defaults.removeObject(forKey: SyncConfig.restoreOwnEventsDefaultsKey)
            let finished = now()
            lastSyncAt = finished
            defaults.set(finished, forKey: SyncConfig.lastSyncAtDefaultsKey)
            lastError = nil
        } catch {
            let message = String(describing: error)
            lastError = message
            if case SyncError.folderUnavailable(let reason) = error {
                folderStatus = .unavailable(reason)
            } else if case SyncError.incompatibleFormat = error {
                folderStatus = .unavailable(message)
            }
            logger.error("同步失败：\(message, privacy: .public)")
            return
        }
        await onSyncCompleted()
    }

    /// (a) 把 outbox 按顺序追加到本设备的事件文件，成功后删除对应 PendingEvent
    private func flushOutbox(io: SyncFolderIO) async throws {
        let pending = try context.fetch(FetchDescriptor<PendingEvent>(sortBy: [SortDescriptor(\.createdAt)]))
        guard !pending.isEmpty else { return }
        // 按事件时间的 UTC 年月分组，组内保持顺序
        var groups: [(fileName: String, items: [PendingEvent])] = []
        for item in pending {
            let at = (try? SyncWireEvent.decode(line: item.line).at) ?? item.createdAt
            let name = SyncConfig.eventFileName(for: at)
            if let i = groups.firstIndex(where: { $0.fileName == name }) {
                groups[i].items.append(item)
            } else {
                groups.append((name, [item]))
            }
        }
        let deviceID = settings.deviceID
        for group in groups {
            let lines = group.items.map(\.line)
            let fileName = group.fileName
            try await Self.background { try io.append(lines: lines, deviceID: deviceID, fileName: fileName) }
            for item in group.items { context.delete(item) }
            try context.save()
        }
    }

    /// (b)(c) 增量读取其他设备的事件文件并合并。
    /// 每个文件的「合并 → 重放受影响条目 → 推进游标」在同一次保存中完成；中途失败整体回滚，
    /// 保证游标前进时 schedule 一定已经按新日志重放过。
    /// 本地库是新建的（旧库打不开被另存，或库文件被删）时，本设备自己的事件文件也读一遍：事件处理幂等，删除优先
    private func pull(io: SyncFolderIO) async throws {
        let deviceID = settings.deviceID
        let excluded = try needsOwnEvents() ? nil : deviceID
        let files = await Self.backgroundValue { io.remoteEventFiles(excluding: excluded) }
        let merger = SyncMerger(context: context)
        var skipped = 0
        var blocked = 0
        for file in files {
            let cursor = try cursor(for: file)
            let offset = cursor.byteOffset
            let url = file.url
            let read: SyncFolderIO.ReadResult
            do {
                read = try await Self.background { try io.readNewLines(at: url, from: offset) }
            } catch {
                // 单个文件读不到（如 iCloud 尚未下载）不阻断其他文件
                logger.error("读取 \(file.deviceID, privacy: .public)/\(file.fileName, privacy: .public) 失败：\(error.localizedDescription, privacy: .public)")
                continue
            }
            var fileOutcome = MergeOutcome()
            try context.commit {
                var newOffset = read.newOffset
                for (line, start) in zip(read.lines, read.lineStarts) {
                    switch Self.classify(line) {
                    case .event(let event):
                        try merger.apply(event, into: &fileOutcome)
                        continue
                    case .corrupt:
                        skipped += 1
                        logger.error("跳过无法解析的事件行（\(file.deviceID, privacy: .public)/\(file.fileName, privacy: .public)）")
                        continue
                    case .unsupported(let type, let v):
                        // 更新版本 App 写出的事件：游标停在这一行之前，升级后从这里继续，不丢事件
                        logger.info("暂停读取 \(file.deviceID, privacy: .public)/\(file.fileName, privacy: .public)：不支持的事件 \(type, privacy: .public) v\(v)")
                        blocked += 1
                        newOffset = start
                    }
                    break
                }
                cursor.byteOffset = newOffset
                try rebuild(fileOutcome.affectedEntryIDs)
            }
        }
        lastSkippedLineCount = skipped
        lastBlockedFileCount = blocked
    }

    /// 库重建后的标记，或库里既没有词条也没有游标（全新的库）
    private func needsOwnEvents() throws -> Bool {
        if defaults.bool(forKey: SyncConfig.restoreOwnEventsDefaultsKey) { return true }
        return try context.fetchCount(FetchDescriptor<Entry>()) == 0 && context.fetchCount(FetchDescriptor<SyncCursor>()) == 0
    }

    private enum LineKind {
        case event(SyncEvent)
        /// 不是本版本能理解的事件（更高的 v、未知类型或未知枚举值），但信封完整
        case unsupported(type: String, v: Int)
        /// 连信封都解析不了（如中断写入留下的半行），或本版本的已知类型缺负载：坏行，跳过
        case corrupt
    }

    private struct Envelope: Decodable { var v: Int; var type: String }

    private static func classify(_ line: Data) -> LineKind {
        if let wire = try? SyncWireEvent.decode(line: line) {
            if let event = wire.event { return .event(event) }
            // 本版本认识的类型与版本却缺负载：升级也读不了，是坏行，跳过而不是卡住后面的事件
            if wire.v <= AppConfig.Sync.eventVersion, SyncWireEvent.Kind(rawValue: wire.type) != nil { return .corrupt }
            return .unsupported(type: wire.type, v: wire.v)
        }
        if let envelope = try? JSONCoding.decoder.decode(Envelope.self, from: line) {
            return .unsupported(type: envelope.type, v: envelope.v)
        }
        return .corrupt
    }

    private func cursor(for file: SyncFolderIO.RemoteFile) throws -> SyncCursor {
        let key = "\(file.deviceID)/\(file.fileName)"
        var d = FetchDescriptor<SyncCursor>(predicate: #Predicate { $0.key == key })
        d.fetchLimit = 1
        if let existing = try context.fetch(d).first { return existing }
        let created = SyncCursor(deviceID: file.deviceID, fileName: file.fileName)
        context.insert(created)
        return created
    }

    /// 重放受影响条目（不保存；调用方与合并结果一起保存）
    private func rebuild(_ ids: Set<UUID>) throws {
        guard !ids.isEmpty else { return }
        try review().rebuildSchedule(for: ids)
    }

    // MARK: 冷备份

    func exportJSON() throws -> Data {
        let entries = try context.fetch(FetchDescriptor<Entry>(sortBy: [SortDescriptor(\.createdAt)])).map { $0.snapshot() }
        let logs = try context.fetch(FetchDescriptor<ReviewLog>(sortBy: [SortDescriptor(\.reviewedAt)])).map { $0.snapshot() }
        let backup = SyncBackup(format: SyncConfig.backupFormatVersion, exportedAt: now(), entries: entries, reviewLogs: logs)
        return try JSONCoding.encoder.encode(backup)
    }

    /// 按 upsert / review 的合并规则导入（幂等），重放受影响条目，并把实际变更发给其他设备。
    /// 返回实际插入或覆盖的数量（重复导入为 0）。
    @discardableResult
    func importJSON(_ data: Data) throws -> ImportSummary {
        let backup = try JSONCoding.decoder.decode(SyncBackup.self, from: data)
        guard backup.format == SyncConfig.backupFormatVersion else { throw SyncError.unsupportedBackupFormat(backup.format) }
        let merger = SyncMerger(context: context)
        var outcome = MergeOutcome()
        try context.commit {
            for s in backup.entries { try merger.apply(.entryUpsert(s), into: &outcome) }
            for log in backup.reviewLogs { try merger.apply(.review(log), into: &outcome) }
            try rebuild(outcome.affectedEntryIDs)
        }
        try context.commit {
            enqueue(outcome.appliedEntries.map { .entryUpsert($0) } + outcome.insertedLogs.map { .review($0) })
        }
        return ImportSummary(entries: outcome.appliedEntries.count, reviewLogs: outcome.insertedLogs.count)
    }

    // MARK: 后台执行文件读写

    private static func background<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .utility, operation: body).value
    }

    private static func backgroundValue<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .utility, operation: body).value
    }
}
