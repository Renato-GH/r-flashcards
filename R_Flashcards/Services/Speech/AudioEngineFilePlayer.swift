//
//  AudioEngineFilePlayer.swift
//  R-Flashcards
//
//  播放已缓存的音频文件：AVAudioEngine + AVAudioPlayerNode + AVAudioUnitTimePitch，变速不变调。
//

import Foundation
import AVFoundation
import OSLog

/// 文件播放抽象，测试时注入假实现
protocol SpeechFilePlaying: AnyObject {
    /// 播放结束（或被 stop / 任务取消）后返回
    func play(fileAt url: URL, speed: PlaybackSpeed) async throws
    func stop()
}

final class AudioEngineFilePlayer: SpeechFilePlaying {
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    /// 每次播放递增；播放结束时只有仍是最新一次才停引擎，避免停掉后来的播放
    private var generation = 0
    /// 输出设备变化（耳机插拔、蓝牙连接）或来电等中断时，系统会停掉引擎、完成回调不一定到达：主动 stop 让等待者返回
    private var observers: [NSObjectProtocol] = []

    init() {
        engine.attach(playerNode)
        engine.attach(timePitch)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        })
        #if os(iOS)
        observers.append(center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main) { [weak self] note in
            // 自己播完释放会话也会收到这个通知，只处理系统停用（来电、其他 App 抢占）
            guard let context = note.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext,
                  context.source == .system else { return }
            MainActor.assumeIsolated { self?.stop() }
        })
        #endif
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func play(fileAt url: URL, speed: PlaybackSpeed) async throws {
        let buffer = try await Self.loadBuffer(url)
        try Task.checkCancellation()

        stop()
        generation += 1
        let current = generation
        try engine.connectNode(playerNode, to: timePitch, format: buffer.format)
        try engine.connectNode(timePitch, to: engine.mainMixerNode, format: buffer.format)
        timePitch.rate = Float(speed.rawValue)
        timePitch.pitch = 0
        engine.prepare()
        try engine.start()

        var startError: (any Error)?
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                // 回调在音频线程上触发，闭包必须是非隔离的
                playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { @Sendable _ in
                    continuation.resume()
                }
                do {
                    try playerNode.playAudio()
                } catch {
                    // continuation 只能恢复一次：这里只停播放器，由上面的完成回调恢复
                    startError = error
                    playerNode.stop()
                }
            }
        } onCancel: {
            Task { @MainActor in self.stop() }
        }
        if generation == current { stop() }
        try Task.checkCancellation()
        if let startError { throw startError }
    }

    func stop() {
        // stop() 会让已排队 buffer 的完成回调立即触发，等待者随之返回
        playerNode.stop()
        if engine.isRunning { engine.stop() }
    }

    /// 整个文件读入内存（单词 / 句子音频很短）；读取经 NSFileCoordinator，且不占用主线程
    @concurrent
    nonisolated private static func loadBuffer(_ url: URL) async throws -> sending AVAudioPCMBuffer {
        try SpeechFileCoordination.read(url) { url in
            let file = try AVAudioFile(forReading: url)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                frameCapacity: AVAudioFrameCount(file.length)) else {
                throw SpeechError.emptyAudio
            }
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { throw SpeechError.emptyAudio }
            return buffer
        }
    }
}

/// iOS 音频会话：playback 类别才能在静音开关打开时出声；朗读时压低其他 App 的音乐（而不是打断），
/// 朗读结束后释放会话并通知其他 App 恢复。macOS 无需配置。由 DefaultSpeechPlayer 在每次播放前后调用
enum SpeechAudioSession {
    private static let logger = Logger(subsystem: AppConfig.bundleID, category: "Speech")
    private static var isConfigured = false

    static func activate() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            if !isConfigured {
                try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
                isConfigured = true
            }
            try session.setActive(true)
        } catch {
            logger.error("音频会话激活失败：\(error.localizedDescription, privacy: .public)")
        }
        #endif
    }

    static func deactivate() {
        #if os(iOS)
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            logger.error("音频会话释放失败：\(error.localizedDescription, privacy: .public)")
        }
        #endif
    }
}
