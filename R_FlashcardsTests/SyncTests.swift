//
//  SyncTests.swift
//  同步引擎（两台模拟设备共用一个临时文件夹）、合并规则、文件层、冷备份
//

import Testing
import Foundation
import SwiftData
@testable import R_Flashcards

// MARK: - 测试辅助

/// 记录 rebuildSchedule 调用的假调度器
private final class SyncFakeReviewScheduler: ReviewScheduler {
    var rebuilt: [Set<UUID>] = []
    var allRebuilt: Set<UUID> { rebuilt.reduce(into: []) { $0.formUnion($1) } }

    func record(_ rating: Rating, for entry: Entry, at: Date) throws -> ReviewLog { throw StubError.notImplemented }
    func undo(_ log: ReviewLog, at: Date) throws { throw StubError.notImplemented }
    func rebuildSchedule(for entryIDs: Set<UUID>) throws { rebuilt.append(entryIDs) }
    func dueQueue(now: Date) throws -> [Entry] { [] }
    func stats(now: Date) throws -> ReviewStats { ReviewStats(dueCount: 0, reviewedToday: 0, retention30d: nil) }
}

/// 整毫秒的固定时间（JSONCoding 只保留到毫秒）
private enum SyncT {
    static let base = Date(timeIntervalSince1970: 1_790_000_000)
    static func at(_ seconds: Int) -> Date { base.addingTimeInterval(TimeInterval(seconds)) }
}

/// 一台模拟设备：独立的内存容器、独立的 UserDefaults（→ 独立 deviceID）
@MainActor
private final class SyncTestDevice {
    let container: ModelContainer
    let settings: AppSettings
    let defaults: UserDefaults
    let review = SyncFakeReviewScheduler()
    var clock = SyncT.base
    var completions = 0
    var engine: FolderSyncEngine!

    var context: ModelContext { container.mainContext }
    var id: String { settings.deviceID }

    /// `defaults` 传入另一台设备的：同一 deviceID、全新的库（模拟库被另存重建）
    init(folder: URL?, defaults: UserDefaults? = nil, sleep: @escaping FolderSyncEngine.Sleep = { _ in throw CancellationError() }) throws {
        container = Fixtures.container()
        self.defaults = defaults ?? UserDefaults(suiteName: "tests.sync.\(UUID().uuidString)")!
        settings = AppSettings(defaults: self.defaults)
        let review = self.review
        engine = FolderSyncEngine(context: container.mainContext, settings: settings, review: { review },
                                  onSyncCompleted: { [unowned self] in self.completions += 1 },
                                  now: { [unowned self] in self.clock }, sleep: sleep, defaults: self.defaults)
        if let folder { try engine.attachFolder(folder) }
    }

    // 模拟本地操作（相当于其他包写库后调用 emit）

    @discardableResult
    func create(_ lemma: String, id: UUID = UUID(), at t: Int) throws -> Entry {
        let e = Entry(id: id, language: .en, lemma: lemma, inputText: lemma, originDeviceID: self.id, createdAt: SyncT.at(t))
        e.content = Fixtures.content()
        e.generationStatus = .ready
        context.insert(e)
        try context.save()
        clock = SyncT.at(t)
        engine.emit(.entryUpsert(e.snapshot()))
        try context.save()
        return e
    }

    func edit(_ id: UUID, lemma: String, at t: Int) throws {
        let e = try #require(try entry(id))
        var s = e.snapshot()
        s.lemma = lemma
        s.updatedAt = SyncT.at(t)
        e.apply(s)
        try context.save()
        clock = SyncT.at(t)
        engine.emit(.entryUpsert(e.snapshot()))
        try context.save()
    }

    func delete(_ id: UUID, at t: Int) throws {
        // 与 EntryActions.delete 一致：连同复习日志一起删除
        try context.fetch(FetchDescriptor<ReviewLog>(predicate: #Predicate { $0.entryID == id })).forEach(context.delete)
        if let e = try entry(id) { context.delete(e) }
        try SyncMerger(context: context).recordTombstone(id, kind: .entry, at: SyncT.at(t))
        clock = SyncT.at(t)
        engine.emit(.entryDelete(entryID: id, deletedAt: SyncT.at(t)))
        try context.save()
    }

    @discardableResult
    func reviewEntry(_ entryID: UUID, rating: Rating = .good, at t: Int) throws -> ReviewLogSnapshot {
        let log = ReviewLog(entryID: entryID, rating: rating, reviewedAt: SyncT.at(t), deviceID: id)
        context.insert(log)
        try context.save()
        clock = SyncT.at(t)
        engine.emit(.review(log.snapshot()))
        try context.save()
        return log.snapshot()
    }

    func undo(_ log: ReviewLogSnapshot, at t: Int) throws {
        if let l = try reviewLog(log.id) { context.delete(l) }
        try SyncMerger(context: context).recordTombstone(log.id, kind: .review, at: SyncT.at(t))
        clock = SyncT.at(t)
        engine.emit(.reviewUndo(logID: log.id, entryID: log.entryID, undoneAt: SyncT.at(t)))
        try context.save()
    }

    // 查询

    func entry(_ id: UUID) throws -> Entry? {
        try context.fetch(FetchDescriptor<Entry>(predicate: #Predicate { $0.id == id })).first
    }

    func reviewLog(_ id: UUID) throws -> ReviewLog? {
        try context.fetch(FetchDescriptor<ReviewLog>(predicate: #Predicate { $0.id == id })).first
    }

    func entrySnapshots() throws -> [EntrySnapshot] {
        try context.fetch(FetchDescriptor<Entry>()).map { $0.snapshot() }.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    func logSnapshots() throws -> Set<ReviewLogSnapshot> {
        Set(try context.fetch(FetchDescriptor<ReviewLog>()).map { $0.snapshot() })
    }

    func pendingCount() throws -> Int { try context.fetchCount(FetchDescriptor<PendingEvent>()) }

    func resetCursors() throws {
        try context.delete(model: SyncCursor.self)
        try context.save()
    }
}

private func makeTempFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "SyncTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// 某设备目录下所有事件文件的全部字节
private func eventBytes(_ folder: URL, device: String) throws -> Data {
    let dir = folder.appending(path: "devices/\(device)", directoryHint: .isDirectory)
    let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter(SyncConfig.isEventFileName).sorted()
    return try names.reduce(into: Data()) { $0.append(try Data(contentsOf: dir.appending(path: $1))) }
}

private func eventLines(_ folder: URL, device: String) throws -> [SyncWireEvent] {
    try eventBytes(folder, device: device).split(separator: UInt8(ascii: "\n")).map { try SyncWireEvent.decode(line: Data($0)) }
}

// MARK: - 线上格式 / 文件层

struct SyncWireFormatTests {
    @Test func allEventKindsRoundTrip() throws {
        let entry = EntrySnapshot(id: UUID(), language: .it, lemma: "sviluppo", inputText: "sviluppo", captures: [],
                                  content: Fixtures.content(language: .it), generationStatus: .ready, generationError: nil,
                                  generationAttempts: 1, lockedFields: [.senses], createdAt: SyncT.at(0), updatedAt: SyncT.at(5),
                                  originDeviceID: "A")
        let log = ReviewLogSnapshot(id: UUID(), entryID: entry.id, rating: .hard, reviewedAt: SyncT.at(9), deviceID: "A")
        let events: [SyncEvent] = [
            .entryUpsert(entry),
            .entryDelete(entryID: entry.id, deletedAt: SyncT.at(10)),
            .review(log),
            .reviewUndo(logID: log.id, entryID: entry.id, undoneAt: SyncT.at(11)),
        ]
        let types = ["entry.upsert", "entry.delete", "review", "review.undo"]
        for (event, type) in zip(events, types) {
            let line = try SyncWireEvent(event, device: "A", emittedAt: SyncT.at(20)).encodedLine()
            #expect(!line.contains(UInt8(ascii: "\n")))
            let object = try #require(JSONSerialization.jsonObject(with: line) as? [String: Any])
            #expect(object["v"] as? Int == 1)
            #expect(object["type"] as? String == type)
            #expect(object["device"] as? String == "A")
            #expect(object["id"] != nil && object["at"] != nil)
            #expect(try SyncWireEvent.decode(line: line).event == event)
        }
    }

    @Test func unknownTypeOrNewerVersionIsIgnored() throws {
        var wire = SyncWireEvent(.entryDelete(entryID: UUID(), deletedAt: SyncT.at(0)), device: "A", emittedAt: SyncT.at(0))
        wire.type = "entry.merge"
        #expect(wire.event == nil)
        wire.type = "entry.delete"; wire.v = 2
        #expect(wire.event == nil)
    }

    @Test func eventFileNameUsesUTCMonth() {
        // 2026-10-31T23:30:00Z（欧洲时区已是 11 月）
        let date = Date(timeIntervalSince1970: 1_793_489_400)
        #expect(SyncConfig.eventFileName(for: date) == "events-2026-10.jsonl")
    }

    @Test func completeLinesKeepsHalfLine() {
        let chunk = Data("{\"a\":1}\n{\"b\":2}\n{\"c\"".utf8)
        let r = SyncFolderIO.completeLines(in: chunk, startingAt: 100)
        #expect(r.lines.count == 2)
        #expect(r.newOffset == 100 + 16)
        let none = SyncFolderIO.completeLines(in: Data("{\"c\"".utf8), startingAt: 7)
        #expect(none.lines.isEmpty && none.newOffset == 7)
    }

    @Test func manifestWrittenAndIncompatibleRejected() throws {
        let folder = try makeTempFolder()
        let io = SyncFolderIO(root: folder)
        try io.ensureManifest()
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "manifest.json"))) as? [String: Any]
        #expect(manifest?["format"] as? Int == 1)
        try Data("{\"format\":2}".utf8).write(to: folder.appending(path: "manifest.json"))
        #expect(throws: SyncError.incompatibleFormat(2)) { try io.ensureManifest() }
    }

    @Test func readNewLinesIsIncremental() throws {
        let folder = try makeTempFolder()
        let io = SyncFolderIO(root: folder)
        try io.append(lines: [Data("one".utf8), Data("two".utf8)], deviceID: "X", fileName: "events-2026-10.jsonl")
        let url = io.deviceDirectory("X").appending(path: "events-2026-10.jsonl")
        let first = try io.readNewLines(at: url, from: 0)
        #expect(first.lines == [Data("one".utf8), Data("two".utf8)])
        try io.append(lines: [Data("three".utf8)], deviceID: "X", fileName: "events-2026-10.jsonl")
        let second = try io.readNewLines(at: url, from: first.newOffset)
        #expect(second.lines == [Data("three".utf8)])
        let third = try io.readNewLines(at: url, from: second.newOffset)
        #expect(third.lines.isEmpty && third.newOffset == second.newOffset)
    }
}

// MARK: - 引擎：两台设备

@MainActor
struct SyncEngineTests {
    @Test func attachWritesManifestAndDeviceInfo() throws {
        let folder = try makeTempFolder()
        let a = try SyncTestDevice(folder: folder)
        #expect(a.engine.folderStatus == .available(folder))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "manifest.json").path))
        let info = try JSONDecoder().decode(SyncFolderIO.DeviceInfo.self,
                                            from: Data(contentsOf: folder.appending(path: "devices/\(a.id)/device.json")))
        #expect(info.platform == a.settings.platformName)
        #expect(a.engine.audioDirectory() == folder.appending(path: "audio", directoryHint: .isDirectory))
        // audioDirectory() 只算路径、不建目录（主线程调用，建目录的文件操作挪到了缓存写入时）；
        // 不存在的目录对缓存查找 / 删除是空操作，store 写入时在后台创建
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "audio").path))
    }

    @Test func notConfiguredEmitStillQueues() async throws {
        let a = try SyncTestDevice(folder: nil)
        #expect(a.engine.folderStatus == .notConfigured)
        #expect(a.engine.audioDirectory() == nil)
        try a.create("phase", at: 0)
        #expect(try a.pendingCount() == 1)
        await a.engine.syncNow()
        #expect(try a.pendingCount() == 1)
        #expect(a.completions == 0)
    }

    @Test func emitDebouncesIntoSync() async throws {
        let folder = try makeTempFolder()
        let a = try SyncTestDevice(folder: folder, sleep: { _ in })
        try a.create("phase", at: 0)
        await a.engine.debounceTask?.value
        #expect(try a.pendingCount() == 0)
        #expect(try eventLines(folder, device: a.id).count == 1)
        #expect(a.engine.lastSyncAt == SyncT.at(0))
        #expect(a.completions == 1)
    }

    @Test func lastWriterWinsBothDirections() async throws {
        let folder = try makeTempFolder()
        let a = try SyncTestDevice(folder: folder), b = try SyncTestDevice(folder: folder)
        let id = try a.create("phase", at: 0).id
        await a.engine.syncNow(); await b.engine.syncNow()
        #expect(try b.entry(id)?.lemma == "phase")
        #expect(b.review.allRebuilt.contains(id))

        try b.edit(id, lemma: "phase B", at: 10)
        await b.engine.syncNow(); await a.engine.syncNow()
        #expect(try a.entry(id)?.lemma == "phase B")

        try a.edit(id, lemma: "phase A", at: 20)
        await a.engine.syncNow(); await b.engine.syncNow()
        #expect(try b.entry(id)?.lemma == "phase A")

        // 较旧的修改晚到：不覆盖
        try b.edit(id, lemma: "phase B old", at: 15)
        try a.edit(id, lemma: "phase A new", at: 30)
        await a.engine.syncNow(); await b.engine.syncNow(); await a.engine.syncNow()
        #expect(try a.entry(id)?.lemma == "phase A new")
        #expect(try b.entry(id)?.lemma == "phase A new")
        #expect(try a.entrySnapshots() == b.entrySnapshots())
    }

    @Test func tieOnUpdatedAtConvergesByDevice() async throws {
        let folder = try makeTempFolder()
        let a = try SyncTestDevice(folder: folder), b = try SyncTestDevice(folder: folder)
        let id = UUID()
        // 两边各自用同一 id、同一时间写入不同版本
        for (device, origin, lemma) in [(a, "device-aaa", "from A"), (b, "device-zzz", "from B")] {
            let e = Entry(id: id, language: .en, lemma: lemma, inputText: lemma, originDeviceID: origin, createdAt: SyncT.at(5))
            device.context.insert(e)
            try device.context.save()
            device.clock = SyncT.at(5)
            device.engine.emit(.entryUpsert(e.snapshot()))
        }
        await a.engine.syncNow(); await b.engine.syncNow(); await a.engine.syncNow()
        #expect(try a.entry(id)?.lemma == "from B")
        #expect(try b.entry(id)?.lemma == "from B")
    }

    @Test func sameVersionWithSubMillisecondDifferenceIsNotNewer() {
        let s = EntrySnapshot(id: UUID(), language: .en, lemma: "x", inputText: "x", captures: [], content: nil,
                              generationStatus: .pending, generationError: nil, generationAttempts: 0, lockedFields: [],
                              createdAt: SyncT.at(0), updatedAt: SyncT.at(0).addingTimeInterval(0.000_4), originDeviceID: "A")
        var decoded = s
        decoded.updatedAt = SyncT.at(0)
        #expect(!SyncMerger.isNewer(decoded, than: s))
        #expect(!SyncMerger.isNewer(s, than: decoded))
    }

    @Test func deleteBeatsOlderUpsertAndLaterUpsert() async throws {
        let folder = try makeTempFolder()
        let a = try SyncTestDevice(folder: folder), b = try SyncTestDevice(folder: folder)
        let id = try a.create("phase", at: 0).id
        try a.reviewEntry(id, at: 1)
        await a.engine.syncNow(); await b.engine.syncNow()
        #expect(try b.logSnapshots().count == 1)

        // A 在 t=10 删除；B 在 t=5 的修改（更旧）尚未同步
        try a.delete(id, at: 10)
        try b.edit(id, lemma: "edited on B", at: 5)
        await a.engine.syncNow(); await b.engine.syncNow(); await a.engine.syncNow()
        #expect(try a.entry(id) == nil)
        #expect(try b.entry(id) == nil)
        #expect(try b.logSnapshots().isEmpty)

        // 删除优先：墓碑之后再到达的较新 upsert（t=20）也不能复活
        let c = try SyncTestDevice(folder: folder)
        let resurrected = Entry(id: id, language: .en, lemma: "back", inputText: "back", originDeviceID: c.id, createdAt: SyncT.at(20))
        c.context.insert(resurrected); try c.context.save()
        c.clock = SyncT.at(20)
        c.engine.emit(.entryUpsert(resurrected.snapshot()))
        await c.engine.syncNow(); await a.engine.syncNow(); await b.engine.syncNow(); await c.engine.syncNow()
        #expect(try a.entry(id) == nil)
        #expect(try b.entry(id) == nil)
        #expect(try c.entry(id) == nil)
    }

    @Test func deleteBeatsNewerRemoteEdit() async throws {
        let folder = try makeTempFolder()
        let a = try SyncTestDevice(folder: folder), b = try SyncTestDevice(folder: folder)
        let id = try a.create("phase", at: 0).id
        try a.reviewEntry(id, at: 1)
        await a.engine.syncNow(); await b.engine.syncNow()
        try a.delete(id, at: 5)
        try b.edit(id, lemma: "kept", at: 8)
        await b.engine.syncNow(); await a.engine.syncNow(); await b.engine.syncNow()
        #expect(try a.entry(id) == nil)
        #expect(try b.entry(id) == nil)
        #expect(try a.logSnapshots() == b.logSnapshots())
    }

    @Test func reviewLogsUnionAndRebuild() async throws {
        let folder = try makeTempFolder()
        let a = try SyncTestDevice(folder: folder), b = try SyncTestDevice(folder: folder)
        let id = try a.create("phase", at: 0).id
        await a.engine.syncNow(); await b.engine.syncNow()
        try a.reviewEntry(id, rating: .good, at: 10)
        try b.reviewEntry(id, rating: .again, at: 11)
        a.review.rebuilt = []; b.review.rebuilt = []
        await a.engine.syncNow(); await b.engine.syncNow(); await a.engine.syncNow()
        #expect(try a.logSnapshots().count == 2)
        #expect(try a.logSnapshots() == b.logSnapshots())
        #expect(a.review.allRebuilt == [id])
        #expect(b.review.allRebuilt == [id])
    }

    @Test func reviewUndoPropagatesAndBlocksLateReview() async throws {
        let folder = try makeTempFolder()
        let a = try SyncTestDevice(folder: folder), b = try SyncTestDevice(folder: folder)
        let id = try a.create("phase", at: 0).id
        let log = try a.reviewEntry(id, at: 10)
        await a.engine.syncNow(); await b.engine.syncNow()
        #expect(try b.reviewLog(log.id) != nil)

        try a.undo(log, at: 11)
        b.review.rebuilt = []
        await a.engine.syncNow(); await b.engine.syncNow()
        #expect(try b.reviewLog(log.id) == nil)
        #expect(b.review.allRebuilt == [id])

        // 重置游标后重读：review 事件被墓碑挡住，不会复活
        try b.resetCursors()
        await b.engine.syncNow()
        #expect(try b.reviewLog(log.id) == nil)
    }

    @Test func reimportIsIdempotent() async throws {
        let folder = try makeTempFolder()
        let a = try SyncTestDevice(folder: folder), b = try SyncTestDevice(folder: folder)
        let x = try a.create("phase", at: 0).id
        let y = try a.create("sviluppo", at: 1).id
        try a.reviewEntry(x, at: 2)
        let undone = try a.reviewEntry(y, at: 3)
        try a.undo(undone, at: 4)
        try a.edit(x, lemma: "phase 2", at: 5)
        try a.delete(y, at: 6)
        await a.engine.syncNow(); await b.engine.syncNow()
        let entries = try b.entrySnapshots(), logs = try b.logSnapshots()
        #expect(entries.count == 1 && entries.first?.lemma == "phase 2")
        #expect(logs.count == 1)

        try b.resetCursors()
        await b.engine.syncNow()
        await b.engine.syncNow()
        #expect(try b.entrySnapshots() == entries)
        #expect(try b.logSnapshots() == logs)
        #expect(try b.entrySnapshots() == a.entrySnapshots())
        #expect(try b.logSnapshots() == a.logSnapshots())
    }

    @Test func cursorReadsOnlyNewCompleteLines() async throws {
        let folder = try makeTempFolder()
        let b = try SyncTestDevice(folder: folder)
        let remote = "remote-device"
        let dir = folder.appending(path: "devices/\(remote)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "events-2026-09.jsonl")

        func line(_ lemma: String, _ t: Int) throws -> Data {
            let s = EntrySnapshot(id: UUID(), language: .en, lemma: lemma, inputText: lemma, captures: [], content: nil,
                                  generationStatus: .pending, generationError: nil, generationAttempts: 0, lockedFields: [],
                                  createdAt: SyncT.at(t), updatedAt: SyncT.at(t), originDeviceID: remote)
            return try SyncWireEvent(.entryUpsert(s), device: remote, emittedAt: SyncT.at(t)).encodedLine()
        }
        func append(_ data: Data) throws {
            let h = try FileHandle(forWritingTo: file); defer { try? h.close() }
            try h.seekToEnd(); try h.write(contentsOf: data)
        }

        var initial = try line("one", 1); initial.append(contentsOf: Data("\nnot json\n".utf8))
        try initial.write(to: file)
        await b.engine.syncNow()
        #expect(try b.entrySnapshots().map(\.lemma) == ["one"])
        #expect(b.engine.lastSkippedLineCount == 1)

        // 半行：不处理
        let two = try line("two", 2)
        try append(two.prefix(10))
        b.review.rebuilt = []
        await b.engine.syncNow()
        #expect(try b.entrySnapshots().count == 1)
        #expect(b.review.rebuilt.isEmpty)

        // 补全后只处理新行
        try append(two.dropFirst(10) + Data("\n".utf8))
        await b.engine.syncNow()
        #expect(Set(try b.entrySnapshots().map(\.lemma)) == ["one", "two"])
        #expect(b.review.rebuilt.count == 1 && b.review.allRebuilt.count == 1)
        #expect(b.engine.lastSkippedLineCount == 0)
        let cursor = try #require(try b.context.fetch(FetchDescriptor<SyncCursor>()).first)
        #expect(cursor.byteOffset == (try Data(contentsOf: file)).count)
    }

    @Test func outboxSurvivesUnavailableFolder() async throws {
        let folder = try makeTempFolder()
        let a = try SyncTestDevice(folder: folder)
        try FileManager.default.removeItem(at: folder)
        try a.create("phase", at: 0)
        try a.create("sviluppo", at: 1)
        await a.engine.syncNow()
        #expect(try a.pendingCount() == 2)
        guard case .unavailable = a.engine.folderStatus else { Issue.record("应为 unavailable"); return }
        #expect(a.engine.audioDirectory() == nil)
        #expect(a.completions == 0)

        // 文件夹恢复：自动补写 manifest / device.json 与全部待写事件（按顺序）
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await a.engine.syncNow()
        #expect(a.engine.folderStatus == .available(folder))
        #expect(try a.pendingCount() == 0)
        #expect(try eventLines(folder, device: a.id).compactMap { $0.entry?.lemma } == ["phase", "sviluppo"])
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "manifest.json").path))
    }

    @Test func writesOnlyOwnDirectoryAndOnlyAppends() async throws {
        let folder = try makeTempFolder()
        let a = try SyncTestDevice(folder: folder), b = try SyncTestDevice(folder: folder)
        let id = try a.create("phase", at: 0).id
        await a.engine.syncNow()
        let aBefore = try eventBytes(folder, device: a.id)

        await b.engine.syncNow()
        try b.edit(id, lemma: "B", at: 5)
        try b.reviewEntry(id, at: 6)
        await b.engine.syncNow()
        #expect(try eventBytes(folder, device: a.id) == aBefore)
        #expect(try eventLines(folder, device: b.id).allSatisfy { $0.device == b.id })

        try a.edit(id, lemma: "A", at: 7)
        await a.engine.syncNow()
        let aAfter = try eventBytes(folder, device: a.id)
        #expect(aAfter.starts(with: aBefore))
        #expect(try eventLines(folder, device: a.id).allSatisfy { $0.device == a.id })

        let devices = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "devices").path)
        #expect(Set(devices) == [a.id, b.id])
    }

    @Test func entryTombstonesAreKept() async throws {
        let folder = try makeTempFolder()
        let a = try SyncTestDevice(folder: folder)
        try a.delete(UUID(), at: 0)
        await a.engine.syncNow()
        a.clock = SyncT.at(0).addingTimeInterval(365 * 24 * 60 * 60)
        await a.engine.syncNow()
        #expect(try a.context.fetchCount(FetchDescriptor<SyncTombstone>()) == 1)
    }

    @Test func newerVersionEventPausesCursorUntilUpgrade() async throws {
        let folder = try makeTempFolder()
        let b = try SyncTestDevice(folder: folder)
        let remote = "remote-device"
        let dir = folder.appending(path: "devices/\(remote)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "events-2026-09.jsonl")
        func upsert(_ lemma: String, _ t: Int) throws -> Data {
            let s = EntrySnapshot(id: UUID(), language: .en, lemma: lemma, inputText: lemma, captures: [], content: nil,
                                  generationStatus: .pending, generationError: nil, generationAttempts: 0, lockedFields: [],
                                  createdAt: SyncT.at(t), updatedAt: SyncT.at(t), originDeviceID: remote)
            return try SyncWireEvent(.entryUpsert(s), device: remote, emittedAt: SyncT.at(t)).encodedLine()
        }
        let first = try upsert("one", 1)
        // 信封完整、但本版本不认识的事件（例如新增的语言枚举值）
        let future = Data(#"{"v":1,"id":"\#(UUID().uuidString)","type":"entry.upsert","at":"2026-09-01T00:00:00.000Z","device":"\#(remote)","entry":{"language":"fr"}}"#.utf8)
        let third = try upsert("three", 3)
        try (first + Data("\n".utf8) + future + Data("\n".utf8) + third + Data("\n".utf8)).write(to: file)

        await b.engine.syncNow()
        #expect(try b.entrySnapshots().map(\.lemma) == ["one"])
        #expect(b.engine.lastBlockedFileCount == 1)
        #expect(b.engine.lastSkippedLineCount == 0)
        let cursor = try #require(try b.context.fetch(FetchDescriptor<SyncCursor>()).first)
        #expect(cursor.byteOffset == first.count + 1)

        // 再同步仍停在原处，不会跳过后面的事件
        await b.engine.syncNow()
        #expect(try b.entrySnapshots().count == 1)
        #expect(b.engine.lastBlockedFileCount == 1)
    }

    /// 本版本认识的类型却缺负载：是坏行，跳过，不卡住后面的事件
    @Test func knownEventMissingPayloadIsSkippedNotBlocking() async throws {
        let folder = try makeTempFolder()
        let b = try SyncTestDevice(folder: folder)
        let remote = "remote-device"
        let dir = folder.appending(path: "devices/\(remote)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let s = EntrySnapshot(id: UUID(), language: .en, lemma: "after", inputText: "after", captures: [], content: nil,
                              generationStatus: .pending, generationError: nil, generationAttempts: 0, lockedFields: [],
                              createdAt: SyncT.at(2), updatedAt: SyncT.at(2), originDeviceID: remote)
        let valid = try SyncWireEvent(.entryUpsert(s), device: remote, emittedAt: SyncT.at(2)).encodedLine()
        let broken = Data(#"{"v":1,"id":"\#(UUID().uuidString)","type":"entry.upsert","at":"2026-09-01T00:00:00.000Z","device":"\#(remote)"}"#.utf8)
        try (broken + Data("\n".utf8) + valid + Data("\n".utf8)).write(to: dir.appending(path: "events-2026-09.jsonl"))

        await b.engine.syncNow()
        #expect(try b.entrySnapshots().map(\.lemma) == ["after"])
        #expect(b.engine.lastSkippedLineCount == 1)
        #expect(b.engine.lastBlockedFileCount == 0)
    }

    /// 库被另存重建（同一 deviceID、全新的库）：本设备自己写过的事件也读回来
    @Test func freshStoreRestoresOwnEvents() async throws {
        let folder = try makeTempFolder()
        let a = try SyncTestDevice(folder: folder)
        let x = try a.create("phase", at: 0).id
        try a.reviewEntry(x, at: 1)
        let y = try a.create("sviluppo", at: 2).id
        try a.delete(y, at: 3)
        await a.engine.syncNow()

        let rebuilt = try SyncTestDevice(folder: folder, defaults: a.defaults)
        #expect(rebuilt.id == a.id)
        await rebuilt.engine.syncNow()
        #expect(try rebuilt.entrySnapshots() == a.entrySnapshots())
        #expect(try rebuilt.logSnapshots() == a.logSnapshots())
        #expect(try rebuilt.entry(y) == nil)
    }

    /// 重建后、第一次同步前就收了新词（库已不是空的）：靠重建标记仍然读回本设备的事件，成功后清除标记
    @Test func restoreFlagReadsOwnEventsEvenIfStoreNotEmpty() async throws {
        let folder = try makeTempFolder()
        let a = try SyncTestDevice(folder: folder)
        try a.create("phase", at: 0)
        await a.engine.syncNow()

        a.defaults.set(true, forKey: SyncConfig.restoreOwnEventsDefaultsKey)
        let rebuilt = try SyncTestDevice(folder: folder, defaults: a.defaults)
        try rebuilt.create("new", at: 5)
        await rebuilt.engine.syncNow()
        #expect(Set(try rebuilt.entrySnapshots().map(\.lemma)) == ["phase", "new"])
        #expect(!a.defaults.bool(forKey: SyncConfig.restoreOwnEventsDefaultsKey))
    }

    @Test func appendRepairsInterruptedHalfLine() throws {
        let folder = try makeTempFolder()
        let io = SyncFolderIO(root: folder)
        let url = io.deviceDirectory("X").appending(path: "events-2026-10.jsonl")
        try FileManager.default.createDirectory(at: io.deviceDirectory("X"), withIntermediateDirectories: true)
        try Data("{\"half".utf8).write(to: url)
        try io.append(lines: [Data("whole".utf8)], deviceID: "X", fileName: "events-2026-10.jsonl")
        #expect(try io.readNewLines(at: url, from: 0).lines == [Data("{\"half".utf8), Data("whole".utf8)])
    }

    @Test func switchingFolderResetsCursorsAndReseedsHistory() async throws {
        let old = try makeTempFolder(), new = try makeTempFolder()
        let a = try SyncTestDevice(folder: old), b = try SyncTestDevice(folder: old)
        let x = try a.create("phase", at: 0).id
        try a.reviewEntry(x, at: 1)
        let y = try a.create("sviluppo", at: 2).id
        try a.delete(y, at: 3)
        await a.engine.syncNow(); await b.engine.syncNow()
        #expect(try b.context.fetchCount(FetchDescriptor<SyncCursor>()) > 0)

        // 模拟两台设备都改选新文件夹（chooseFolder 需要书签，这里直接走同一路径）
        for device in [a, b] {
            device.settings.syncFolderBookmark = Data()
            try device.engine.attachFolder(new)
            try device.engine.reseedForNewFolder()
            #expect(try device.context.fetchCount(FetchDescriptor<SyncCursor>()) == 0)
        }
        // 新设备只连新文件夹，也能拿到全部历史（含删除）
        let c = try SyncTestDevice(folder: new)
        await a.engine.syncNow(); await b.engine.syncNow(); await c.engine.syncNow()
        #expect(try c.entrySnapshots() == a.entrySnapshots())
        #expect(try c.logSnapshots() == a.logSnapshots())
        #expect(try c.entry(y) == nil)
    }

    @Test func exportImportRoundTrip() throws {
        let a = try SyncTestDevice(folder: nil)
        let x = try a.create("phase", at: 0)
        x.captures = [CaptureContext(sentence: "We're in the early phase.", sourceType: .web, sourceTitle: "t",
                                     sourceURL: "https://example.com/a", capturedAt: SyncT.at(0))]
        x.lockedFields = [.examples, .senses]
        try a.context.save()
        try a.create("sviluppo", at: 1)
        try a.reviewEntry(x.id, rating: .hard, at: 2)
        try a.reviewEntry(x.id, rating: .good, at: 3)
        let data = try a.engine.exportJSON()

        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["format"] as? Int == 1)
        #expect(object["exportedAt"] != nil)

        let c = try SyncTestDevice(folder: nil)
        let summary = try c.engine.importJSON(data)
        #expect(summary == ImportSummary(entries: 2, reviewLogs: 2))
        #expect(try c.entrySnapshots() == a.entrySnapshots())
        #expect(try c.logSnapshots() == a.logSnapshots())
        #expect(c.review.allRebuilt.contains(x.id))
        // 导入的变更进入 outbox，之后同步给其他设备
        #expect(try c.pendingCount() == 4)

        #expect(try c.engine.importJSON(data) == ImportSummary(entries: 0, reviewLogs: 0))
        #expect(try c.entrySnapshots() == a.entrySnapshots())
        #expect(try c.engine.exportJSON().count > 0)
    }

    @Test func importRejectsUnknownFormat() throws {
        let a = try SyncTestDevice(folder: nil)
        let data = Data("{\"format\":9,\"exportedAt\":\"2026-10-10T00:00:00.000Z\",\"entries\":[],\"reviewLogs\":[]}".utf8)
        #expect(throws: SyncError.unsupportedBackupFormat(9)) { try a.engine.importJSON(data) }
    }
}
