//
//  SyncFolderIO.swift
//  R-Flashcards
//
//  同步文件夹的读写层（与合并逻辑分离，可直接针对临时目录测试）。
//  所有读写都经过 NSFileCoordinator；安全作用域访问由 FolderSyncEngine 持有。
//  只追加写本设备目录，不改写、不删除历史行。
//

import Foundation

nonisolated struct SyncFolderIO: Sendable {
    let root: URL

    struct DeviceInfo: Codable, Sendable, Equatable {
        var name: String
        var platform: String
    }

    private struct Manifest: Codable { var format: Int }

    /// 其他设备的一个事件文件
    struct RemoteFile: Sendable, Equatable {
        var deviceID: String
        var fileName: String
        var url: URL
    }

    /// 一次增量读取的结果
    struct ReadResult: Sendable, Equatable {
        /// 完整行（不含换行符；空行已去掉）
        var lines: [Data]
        /// 每一行在文件中的起始偏移（与 `lines` 一一对应）：遇到暂不能处理的事件时，游标停在该行之前
        var lineStarts: [Int] = []
        /// 下次读取的起点
        var newOffset: Int
    }

    var devicesDirectory: URL { root.appending(path: AppConfig.Sync.devicesFolderName, directoryHint: .isDirectory) }
    var audioDirectory: URL { root.appending(path: AppConfig.Speech.audioFolderName, directoryHint: .isDirectory) }

    func deviceDirectory(_ deviceID: String) -> URL {
        devicesDirectory.appending(path: deviceID, directoryHint: .isDirectory)
    }

    // MARK: 可用性

    /// 根目录存在且是文件夹
    func checkReachable() throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            throw SyncError.folderUnavailable(String(localized: "the folder doesn’t exist or can’t be opened"))
        }
    }

    // MARK: manifest / device.json

    /// manifest 不存在则写入；存在且格式不兼容则报错
    func ensureManifest() throws {
        let url = root.appending(path: AppConfig.Sync.manifestFileName)
        // 旧系统上未下载的 iCloud 文件只有占位文件：不能当作「不存在」而覆盖写入
        let placeholder = root.appending(path: ".\(AppConfig.Sync.manifestFileName)\(SyncConfig.iCloudPlaceholderSuffix)")
        if !FileManager.default.fileExists(atPath: url.path), FileManager.default.fileExists(atPath: placeholder.path) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            throw SyncError.folderUnavailable(String(localized: "manifest.json hasn’t been downloaded from iCloud yet"))
        }
        if let data = try coordinatedRead(url) {
            let manifest = try JSONCoding.decoder.decode(Manifest.self, from: data)
            guard manifest.format == AppConfig.Sync.formatVersion else {
                throw SyncError.incompatibleFormat(manifest.format)
            }
            return
        }
        try coordinatedReplace(url, with: JSONCoding.encoder.encode(Manifest(format: AppConfig.Sync.formatVersion)))
    }

    /// 写本设备的 device.json（只在内容变化时写）
    func writeDeviceInfo(deviceID: String, info: DeviceInfo) throws {
        let url = deviceDirectory(deviceID).appending(path: AppConfig.Sync.deviceFileName)
        let data = try JSONCoding.encoder.encode(info)
        if try coordinatedRead(url) == data { return }
        try FileManager.default.createDirectory(at: deviceDirectory(deviceID), withIntermediateDirectories: true)
        try coordinatedReplace(url, with: data)
    }

    // MARK: 追加写（本设备）

    /// 把若干行按顺序追加到 `devices/<deviceID>/<fileName>`，每行后加换行符。
    /// 上次写入中断留下没有换行的半行时，先补一个换行，避免新事件拼在半行后面一起被当成坏行。
    func append(lines: [Data], deviceID: String, fileName: String) throws {
        guard !lines.isEmpty else { return }
        let dir = deviceDirectory(deviceID)
        let file = dir.appending(path: fileName)
        var payload = Data()
        for line in lines {
            payload.append(line)
            payload.append(Self.newline)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var coordError: NSError?
        var innerError: Error?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forMerging, error: &coordError) { url in
            do {
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                }
                let handle = try FileHandle(forUpdating: url)
                defer { try? handle.close() }
                let size = try handle.seekToEnd()
                if size > 0 {
                    try handle.seek(toOffset: size - 1)
                    if try handle.read(upToCount: 1) != Data([Self.newline]) {
                        try handle.write(contentsOf: Data([Self.newline]))
                    }
                    try handle.seekToEnd()
                }
                try handle.write(contentsOf: payload)
            } catch { innerError = error }
        }
        if let error = coordError ?? innerError { throw error }
    }

    // MARK: 读取（其他设备）

    /// 列出 `devices/` 下除 `excluding` 外所有设备的事件文件（按设备、文件名排序；`excluding` 为 nil 时含本设备）。
    /// 遇到 iCloud 占位文件时请求下载，本轮跳过。
    func remoteEventFiles(excluding ownDeviceID: String?) -> [RemoteFile] {
        let fm = FileManager.default
        let deviceIDs = ((try? fm.contentsOfDirectory(atPath: devicesDirectory.path)) ?? [])
            .filter { !$0.hasPrefix(".") && $0 != ownDeviceID }
            .sorted()
        var result: [RemoteFile] = []
        for deviceID in deviceIDs {
            let dir = deviceDirectory(deviceID)
            let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            for name in names.sorted() {
                if name.hasPrefix("."), name.hasSuffix(SyncConfig.iCloudPlaceholderSuffix) {
                    let real = String(name.dropFirst().dropLast(SyncConfig.iCloudPlaceholderSuffix.count))
                    if SyncConfig.isEventFileName(real) {
                        try? fm.startDownloadingUbiquitousItem(at: dir.appending(path: real))
                    }
                    continue
                }
                guard SyncConfig.isEventFileName(name) else { continue }
                result.append(RemoteFile(deviceID: deviceID, fileName: name, url: dir.appending(path: name)))
            }
        }
        return result
    }

    /// 从 `offset` 起增量读取，只返回以换行结尾的完整行。
    /// 文件比游标短（不应发生：只追加）时从头重读——处理是幂等的。
    func readNewLines(at url: URL, from offset: Int) throws -> ReadResult {
        requestDownloadIfNeeded(url)
        var coordError: NSError?
        var innerError: Error?
        var chunk = Data()
        var start = offset
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { url in
            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let size = Int(try handle.seekToEnd())
                if size < start { start = 0 }
                guard size > start else { return }
                try handle.seek(toOffset: UInt64(start))
                chunk = try handle.readToEnd() ?? Data()
            } catch { innerError = error }
        }
        if let error = coordError ?? innerError { throw error }
        return Self.completeLines(in: chunk, startingAt: start)
    }

    /// 切出完整行；末尾不带换行的半行留到下次
    static func completeLines(in chunk: Data, startingAt start: Int) -> ReadResult {
        guard let lastNewline = chunk.lastIndex(of: newline) else {
            return ReadResult(lines: [], newOffset: start)
        }
        let consumed = chunk[chunk.startIndex...lastNewline]
        let slices = consumed.split(separator: newline, omittingEmptySubsequences: true)
        return ReadResult(lines: slices.map { Data($0) },
                          lineStarts: slices.map { start + ($0.startIndex - chunk.startIndex) },
                          newOffset: start + consumed.count)
    }

    // MARK: 内部

    private static let newline = UInt8(ascii: "\n")

    private func requestDownloadIfNeeded(_ url: URL) {
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard values?.isUbiquitousItem == true, values?.ubiquitousItemDownloadingStatus != .current else { return }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
    }

    /// 文件不存在时返回 nil
    private func coordinatedRead(_ url: URL) throws -> Data? {
        requestDownloadIfNeeded(url)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var coordError: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { url in
            result = Result { try Data(contentsOf: url) }
        }
        if let coordError { throw coordError }
        return try result?.get()
    }

    /// 整体替换小文件（只用于 manifest / device.json，不用于事件日志）
    private func coordinatedReplace(_ url: URL, with data: Data) throws {
        var coordError: NSError?
        var innerError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { url in
            do { try data.write(to: url, options: .atomic) } catch { innerError = error }
        }
        if let error = coordError ?? innerError { throw error }
    }
}
