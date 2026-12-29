//
//  AppConfig.swift
//  R-Flashcards
//
//  集中常量（端点、模型、音色 ID、慢放档位、超时等不得散落硬编码）。
//  用户可改的项在 AppSettings 中保存，这里只提供默认值 / 预设。
//

import Foundation

nonisolated enum AppConfig {
    static let bundleID = Bundle.main.bundleIdentifier ?? "R-Flashcards"
    /// 存储文件名（v2 数据格式）
    static let storeFileName = "RFlashcards-v2.store"
    /// 打不开的旧库另存后的文件名（UserDefaults key）；界面提示一次后清除
    static let storeSetAsideDefaultsKey = "store.setAsideBackup"

    enum Keychain {
        static let service = LocalDefaults.shared.keychainService ?? "io.github.renato-gh.R-Flashcards"
    }

    // MARK: LLM

    enum LLM {
        static let requestTimeout: TimeInterval = 30
        /// 输出上限（含推理 token）：2026-10-11 live eval 实测最大 511（gpt-6-luna low / deepseek-flash），留约 8 倍余量，防止输出失控
        static let maxOutputTokens = 4096
        static let promptVersion = 2
        static let maxConcurrentGenerations = 2
        static let autoRetryLimit = 1
        static let autoRetryDelay: TimeInterval = 30
        static let maxSenses = 3
        static let maxExamples = 3

        /// 预留、暂不接入的提供方（设置中不可启用）
        static let reservedProviderIDs: Set<String> = ["anthropic"]

        /// 预设；顺序即默认的主 / 备顺序（openai 主，deepseek 备）
        static let presets: [LLMProviderConfig] = [
            LLMProviderConfig(id: "openai", displayName: "OpenAI",
                              baseURL: URL(string: "https://api.openai.com/v1")!,
                              model: "gpt-6-luna", reasoningEffort: "low",
                              keychainAccount: "llm.openai", enabled: true),
            LLMProviderConfig(id: "deepseek", displayName: "DeepSeek",
                              baseURL: URL(string: "https://api.deepseek.com")!,
                              model: "deepseek-flash", reasoningEffort: "none",
                              keychainAccount: "llm.deepseek", enabled: true),
            // 预留，暂不接入
            LLMProviderConfig(id: "anthropic", displayName: "Anthropic",
                              baseURL: URL(string: "https://api.anthropic.com/v1")!,
                              model: "claude-haiku-5-5", reasoningEffort: nil,
                              keychainAccount: "llm.anthropic", enabled: false),
        ]
    }

    // MARK: 系统词典

    enum Dictionary {
        /// 单个摘录的最大字符数
        static let maxExcerptLength = 1_500
        /// 所有摘录合计的最大字符数
        static let maxTotalExcerptLength = 4_000
        /// 按语言查询的词典名称（DCSDictionaryGetName 的返回值，前缀匹配）；顺序即优先级
        static let dictionaryNames: [Language: [String]] = [
            .en: ["Oxford Paravia Il Dizionario inglese", "New Oxford American Dictionary", "Oxford Dictionary of English"],
            .it: ["Dizionario italiano da un affiliato di Oxford University Press", "Oxford Paravia Il Dizionario inglese"],
        ]
        /// 词典补正已有结论的条目（UserDefaults key；值为 [id: updatedAt]）
        static let enrichmentSettledDefaultsKey = "dictionary.enrichmentSettled"
        /// 词典补正遇到暂时性失败（网络 / 提供方）后，多久之内不再重试同一条目
        static let enrichmentRetryInterval: TimeInterval = 10 * 60
    }

    // MARK: 语音

    /// 词条内容与朗读旁显示的说明
    static let aiContentNotice = String(localized: "AI-generated content and speech may contain mistakes")
    static let showsAIContentNotice = LocalDefaults.shared.hidesAIContentNotice != true

    enum Speech {
        static let systemEngineID = "system"
        static let httpEngineID = "http"
        static let realtimeEngineID = "realtime"
        static let requestTimeout: TimeInterval = 30
        /// 输出上限（含推理 token）：2026-10-11 live eval 实测最大 511（gpt-6-luna low / deepseek-flash），留约 8 倍余量，防止输出失控
        static let maxOutputTokens = 4096
        /// 系统语音单次朗读的最长等待：超时视为卡住（代理回调没有到达），停止并返回
        static let systemSpeechTimeout: TimeInterval = 60
        /// 后台预生成音频的最大并发数（批量收词时不一次打开太多连接）
        static let maxConcurrentPrefetches = 2
        /// 朗读结束后多久释放音频会话（这段时间内的下一次朗读沿用会话）
        static let sessionReleaseDelay: TimeInterval = 1
        /// 系统语音：实际播放倍速 → `AVSpeechUtterance.rate` 的实测对照（2026-10-11，macOS 默认 en-US / it-IT 音色，
        /// 渲染整句后按时长计算）。语速曲线是非线性的：rate 0（最小值）也只有约 0.56×，0.75× 约在 0.22，1× 为系统默认 0.5
        static let systemRateCalibration: [(speed: Double, utteranceRate: Float)] = [(0.56, 0.0), (0.75, 0.22), (1.0, 0.5)]
        static let speeds: [PlaybackSpeed] = PlaybackSpeed.allCases
        static let audioFolderName = "audio"
        static let audioFileExtension = "mp3"
        /// Realtime 引擎把 PCM 编码为 AAC 后缓存
        static let realtimeAudioFileExtension = "m4a"
        /// 缓存查找时依次尝试的扩展名
        static let cachedAudioFileExtensions = [audioFileExtension, realtimeAudioFileExtension]

        enum StepFun {
            static let baseURL = URL(string: "https://api.stepfun.ai/step_plan/v1")!
            static let model = "stepaudio-2.5-tts"
            static let keychainAccount = "tts.stepfun"
            /// Step Plan 套餐自带的音色（固定显示在候选里，不可删除）
            static let presetVoiceIDs = [
                "elegantgentle-female",
                "lively-girl",
                "livelybreezy-female",
                "magnetic-voiced-male",
                "soft-spoken-gentleman",
                "vibrant-youth",
                "zixinnansheng",
            ]
            /// 初始的自定义候选：默认为空，用户在设置中填写自己的音色 ID
            static let candidateVoiceIDs: [String] = []
            /// 在设置中切换到 StepFun 时先选中的音色
            static let defaultVoiceID = "elegantgentle-female"
        }

        /// OpenAI Realtime：`gpt-realtime-2.1-mini`，WebSocket；复用 LLM 的 OpenAI 密钥
        enum Realtime {
            static let baseURL = URL(string: "wss://api.openai.com/v1/realtime")!
            static let model = "gpt-realtime-2.1-mini"
            static let keychainAccount = "llm.openai"
            static let voiceIDs = ["marin", "cedar"]
            static let defaultVoiceID = "marin"
            static let sampleRate: Double = 24_000
            static let instructions: [Language: String] = [
                .en: "You are a text-to-speech engine. Read the user's text aloud exactly as written, in natural English. Do not add, translate or comment on anything.",
                .it: "You are a text-to-speech engine. Read the user's text aloud exactly as written, in standard Italian with a native accent. Do not add, translate or comment on anything.",
            ]

            static func profile(for language: Language, voiceID: String = defaultVoiceID) -> VoiceProfile {
                VoiceProfile(engineID: realtimeEngineID, voiceID: voiceID, model: model, baseURL: baseURL,
                             keychainAccount: keychainAccount, instructions: instructions[language])
            }
        }

        /// 默认音色配置：都用系统语音（不需要 API Key，不产生费用）；云端音色由用户在设置中选择
        static let defaultProfiles: [Language: VoiceProfile] = [
            .en: VoiceProfile(engineID: systemEngineID, voiceID: "", model: nil, baseURL: nil),
            .it: VoiceProfile(engineID: systemEngineID, voiceID: "", model: nil, baseURL: nil),
        ]
    }

    // MARK: 复习

    enum Review {
        static let desiredRetention = 0.9
        static let enableFuzz = true
        static let retentionWindowDays = 30
        /// 按 id 批量查询时每批的数量
        static let fetchBatchSize = 500
        /// 复习页收到保存通知后等多久再刷新（合并连续的保存）
        static let reloadDebounce: TimeInterval = 0.3
        /// 开始复习后超过这么久没有操作，回到开始页
        static let sessionIdleTimeout: TimeInterval = 5 * 60
    }

    // MARK: 同步

    enum Sync {
        static let formatVersion = 1
        static let eventVersion = 1
        static let manifestFileName = "manifest.json"
        static let devicesFolderName = "devices"
        static let deviceFileName = "device.json"
        static let debounce: TimeInterval = 3
    }

    // MARK: 收词

    enum Capture {
        /// 词或短语的最大长度（服务菜单 / 快捷指令可能误把整段文字送进来）
        static let maxInputLength = 120
        /// 原句的最大长度
        static let maxSentenceLength = 1000
    }

    // MARK: 界面

    /// 主窗口的 WindowGroup id（「新建窗口」用）
    static let mainWindowID = "main"

    /// 界面字号：任何文字不小于 minimumFontSize
    enum Display {
        static let minimumFontSize: Double = 14
        static let maximumFontSize: Double = 28
        static let fontSizeStep: Double = 1
        /// 日期、相对时间跟随界面语言（系统语言没有对应翻译时，界面和日期都用英文），日月顺序跟随地区
        static let locale: Locale = {
            var components = Locale.Components(locale: .current)
            components.languageComponents = Locale.Language.Components(
                identifier: Bundle.main.preferredLocalizations.first ?? "en"
            )
            return Locale(components: components)
        }()
        #if os(macOS)
        static let defaultFontSize: Double = 16
        #else
        static let defaultFontSize: Double = 17
        #endif
        static var fontSizeRange: ClosedRange<Double> { minimumFontSize...maximumFontSize }
    }

    enum Layout {
        /// 视图内的间距：同一条目的两行文字 / 文字与附注 / 行内并列的小标签 / 并列的信息组
        static let lineSpacing: CGFloat = 2
        static let stackSpacing: CGFloat = 4
        static let inlineSpacing: CGFloat = 6
        static let groupSpacing: CGFloat = 8
        static let sheetMinWidth: CGFloat = 420
        static let sheetMinHeight: CGFloat = 260
        static let editorMinWidth: CGFloat = 420
        static let editorMinHeight: CGFloat = 600
        /// 复习卡片的最大宽度（宽窗口里不拉满）
        static let reviewCardMaxWidth: CGFloat = 600
        /// 设置页数字输入框宽度
        static let numberFieldWidth: CGFloat = 64
        /// 自定义按钮（AppButtonStyle）
        static let buttonHorizontalPadding: CGFloat = 12
        static let buttonVerticalPadding: CGFloat = 6
        static let buttonCornerRadius: CGFloat = 8
        static let buttonIconSpacing: CGFloat = 6
        static let pressedOpacity: Double = 0.7
        static let disabledOpacity: Double = 0.4

        // 界面美化：间距阶梯 4 / 8 / 12 / 16 / 24 / 32，圆角 chip 6 / 控件 10 / 评分 12 / 卡片 16
        static let screenPadding: CGFloat = 24
        static let cardPadding: CGFloat = 24
        static let cardCornerRadius: CGFloat = 16
        static let cardBorderWidth: CGFloat = 1
        static let cardShadowRadius: CGFloat = 12
        static let cardShadowY: CGFloat = 4
        static let cardShadowOpacity: Double = 0.05
        static let chipCornerRadius: CGFloat = 6
        static let chipHorizontalPadding: CGFloat = 8
        static let chipVerticalPadding: CGFloat = 2
        static let keycapHorizontalPadding: CGFloat = 5
        static let keycapCornerRadius: CGFloat = 5
        static let keycapBorderOpacity: Double = 0.45
        static let filterChipHorizontalPadding: CGFloat = 12
        static let filterChipVerticalPadding: CGFloat = 4
        static let progressBarHeight: CGFloat = 6
        static let progressBarMinWidth: CGFloat = 80
        /// 复习开始页卡片宽度
        static let reviewStartCardWidth: CGFloat = 360
        /// 设置页同步状态圆点
        static let statusDotSize: CGFloat = 8
        static let rateButtonCornerRadius: CGFloat = 12
        /// 评分按钮：三个等宽（文字更长时随文字变宽），不随窗口拉伸
        static let rateButtonMinWidth: CGFloat = 120
        static let rateButtonHorizontalPadding: CGFloat = 16
        static let rateButtonSpacing: CGFloat = 12
        /// 单独的主按钮（显示答案、开始复习）的最小宽度；文字更长时随文字变宽
        static let primaryButtonMinWidth: CGFloat = 200
        #if os(macOS)
        static let rateButtonMinHeight: CGFloat = 48
        #else
        static let rateButtonMinHeight: CGFloat = 56
        #endif
        /// 朗读按钮的圆形底：图标四周留白
        static let speakButtonPadding: CGFloat = 8
        /// 详情页复习状态小卡片的最小宽度
        static let statTileMinWidth: CGFloat = 110
        /// Mac 词条库左栏宽度：默认刚好放下单词，拖动范围 min…max
        static let libraryListMinWidth: CGFloat = 180
        static let libraryListMaxWidth: CGFloat = 480
        /// 行内容以外的留白（列表行内边距 + 左栏左右边距）
        static let libraryRowChrome: CGFloat = 40
        /// 分隔条的可拖动区域宽度
        static let splitHandleWidth: CGFloat = 8
        /// iPhone 词条库右下角的添加按钮
        static let floatingButtonSize: CGFloat = 56
        static let floatingButtonPadding: CGFloat = 20
        static let floatingButtonShadowRadius: CGFloat = 9
        static let floatingButtonShadowY: CGFloat = 6
        static let floatingButtonShadowOpacity: Double = 0.22
    }

    // MARK: 测试

    /// App 作为单元测试宿主运行时为 true：使用内存存储、不启动后台服务
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}
