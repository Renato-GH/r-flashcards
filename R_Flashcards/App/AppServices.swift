//
//  AppServices.swift
//  R-Flashcards
//
//  @Observable 服务容器，通过 SwiftUI 环境注入；App Intents / 服务菜单通过 `AppServices.shared` 访问。
//

import Foundation
import Observation
import OSLog
import SwiftData
#if os(macOS)
import AppKit
#endif

@Observable
final class AppServices {
    let container: ModelContainer
    let settings: AppSettings
    let secrets: any SecretStore

    private(set) var generation: any GenerationQueue
    private(set) var dictionary: any DictionaryLookup
    private(set) var enrichment: any EnrichmentService
    private(set) var speech: any SpeechPlayer
    private(set) var review: any ReviewScheduler
    private(set) var sync: any SyncEngine
    private(set) var capture: any CaptureService
    #if os(macOS)
    /// 服务菜单（NSServices）的接收者；需要强引用
    @ObservationIgnored private(set) var servicesMenuProvider: ServicesMenuProvider?
    #endif

    /// 旧库打不开、已另存重建时给用户的提示（每次重建只提示一次）
    private(set) var storeSetAsideNotice: String?

    var context: ModelContext { container.mainContext }

    init(container: ModelContainer, settings: AppSettings, secrets: any SecretStore) {
        self.container = container
        self.settings = settings
        self.secrets = secrets
        storeSetAsideNotice = settings.defaults.string(forKey: AppConfig.storeSetAsideDefaultsKey).map { backup in
            String(localized: "The database couldn’t be opened. It was saved as:\n\(backup)\n\nIf you had set up a sync folder, the next sync restores all entries and review history from the event log.")
        }
        let context = container.mainContext

        // 1. 服务之间通过闭包延迟取用当前实例；Swift 要求先完成全部存储属性初始化才能捕获 self，所以先放占位实现
        let dictionary = SystemDictionaryLookup()
        let client = OpenAIResponsesClient(secrets: secrets)
        self.dictionary = dictionary
        review = StubReviewScheduler(context: context)
        sync = StubSyncEngine()
        speech = StubSpeechPlayer()
        generation = StubGenerationQueue()
        enrichment = StubEnrichmentService()
        capture = StubCaptureService(context: context, settings: settings, generation: { StubGenerationQueue() }, sync: { StubSyncEngine() })

        // 2. 真实实现（初始化完成后才能在闭包中捕获 self）
        review = FSRSReviewScheduler(context: context, settings: settings, sync: { [unowned self] in self.sync })
        sync = FolderSyncEngine(context: context, settings: settings,
                                review: { [unowned self] in self.review },
                                onSyncCompleted: { [unowned self] in await self.enrichment.enrichUnverified() },
                                defaults: settings.defaults)
        speech = DefaultSpeechPlayer.makeDefault(settings: settings, secrets: secrets, sync: { [unowned self] in self.sync })
        generation = DefaultGenerationQueue(context: context, settings: settings, client: client, dictionary: dictionary,
                                            sync: sync, speech: speech)
        enrichment = DictionaryEnrichmentService(context: context, settings: settings, llm: client, dictionary: dictionary,
                                                 sync: { [unowned self] in self.sync })
        capture = DefaultCaptureService(context: context, settings: settings,
                                        generation: { [unowned self] in self.generation },
                                        sync: { [unowned self] in self.sync })
        #if os(macOS)
        servicesMenuProvider = ServicesMenuProvider(capture: { [unowned self] in self.capture })
        #endif
    }

    /// App 运行时使用的唯一实例
    static let shared: AppServices = {
        if AppConfig.isRunningTests {
            return AppServices(container: makeContainer(inMemory: true), settings: AppSettings(defaults: UserDefaults(suiteName: "tests.\(UUID().uuidString)")!), secrets: InMemorySecretStore())
        }
        return AppServices(container: makeContainer(inMemory: false), settings: AppSettings(), secrets: KeychainStore())
    }()

    @ObservationIgnored private var hasStarted = false

    /// 启动后台工作（测试宿主下不调用）；只执行一次
    func start() {
        guard !AppConfig.isRunningTests, !hasStarted else { return }
        hasStarted = true
        #if os(macOS)
        NSApplication.shared.servicesProvider = servicesMenuProvider
        NSUpdateDynamicServices()
        #endif
        generation.resumePending()
        Task {
            await sync.syncNow()
            await enrichment.enrichUnverified()
        }
    }

    static func makeContainer(inMemory: Bool) -> ModelContainer {
        let schema = Schema(AppSchema.models)
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else {
            let url = URL.applicationSupportDirectory.appending(path: AppConfig.storeFileName)
            try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
            configuration = ModelConfiguration(schema: schema, url: url)
        }
        do {
            return try ModelContainer(for: schema, configurations: configuration)
        } catch where !inMemory {
            // 打不开现有的库（例如以后改了模型）：不要每次启动都崩溃。把旧库改名留作备份，用新库启动；
            // 配置了同步文件夹时，下次同步连本设备自己的事件文件一起读回全部词条与复习记录，界面提示备份位置
            Logger(subsystem: AppConfig.bundleID, category: "Store").error("无法打开数据库，已另存旧库并新建：\(error, privacy: .public)")
            let backup = setAsideStore(at: configuration.url)
            UserDefaults.standard.set(true, forKey: SyncConfig.restoreOwnEventsDefaultsKey)
            UserDefaults.standard.set(backup, forKey: AppConfig.storeSetAsideDefaultsKey)
            do {
                return try ModelContainer(for: schema, configurations: configuration)
            } catch {
                fatalError("无法创建 ModelContainer：\(error)")
            }
        } catch {
            fatalError("无法创建 ModelContainer：\(error)")
        }
    }

    /// `RFlashcards-v2.store`（及 -shm / -wal）→ `RFlashcards-v2.store.broken-<时间>`；返回主文件的备份路径
    private static func setAsideStore(at url: URL) -> String {
        let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
        for suffix in ["", "-shm", "-wal"] {
            let file = URL(filePath: url.path(percentEncoded: false) + suffix)
            guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { continue }
            try? FileManager.default.moveItem(at: file, to: URL(filePath: file.path(percentEncoded: false) + ".broken-\(stamp)"))
        }
        return url.path(percentEncoded: false) + ".broken-\(stamp)"
    }

    func dismissStoreSetAsideNotice() {
        storeSetAsideNotice = nil
        settings.defaults.removeObject(forKey: AppConfig.storeSetAsideDefaultsKey)
    }
}
