# R-Flashcards

[English](README.md) | **简体中文**

Mac 和 iPhone 上的间隔复习单词卡，给学英语和意大利语的中文母语者用。遇到一个词就存下来，可以带上原句：词条由大模型撰写，在 Mac 上，发音和语法以 macOS 系统词典为依据。

适合已经有自己的 API key、并且愿意用 Xcode 自己编译的人。

<p>
  <img src="docs/images/library.zh-CN.png" alt="词条库和词条详情" width="100%">
  <img src="docs/images/card-front.zh-CN.png" alt="卡片正面：挖空的例句" width="49%">
  <img src="docs/images/card-back.zh-CN.png" alt="卡片背面：答案和释义" width="49%">
</p>

## 功能

**以词典为依据的词条（Mac）**

- App 先查 macOS 系统词典，再把摘录交给大模型，要求发音、词性、阴阳性和复数以摘录为准。
- App 在摘录原文里找得到的发音，才标为来自词典；找不到的标为「未校验」。
- 英语给出英美音标；意大利语给出音节和重音（如 `cà·me·ra`），不用音标。
- 每个词条有 1 到 3 个义项，用英语或意大利语解释，并附一行中文简释；例句最多 3 条。

**收词**

- App 内快速添加，可以附原句和来源。
- 「快捷指令」动作「Add to R-Flashcards」，可以放进 iPhone 的共享表单，或在 Mac 上设成键盘快捷键。
- macOS 服务菜单：选中文字后直接添加。

**复习**

- 用 FSRS-6 安排复习，三档反馈：想不起来、有点模糊、想起来了。
- 存了原句的词，卡片正面是挖掉这个词的原句。
- Mac 上可以全程用键盘，也可以撤销上一次评分。

**朗读**

- 默认用系统语音，英语可以用 Personal Voice。
- 可选云端语音：OpenAI Realtime、StepFun，都可以填自己的音色 ID。
- 1×、0.75×、0.5× 三档速度。

**编辑和数据**

- 词条的每个部分都能改。改过的部分会锁定，重新生成时不会被覆盖。
- 通过你选定的文件夹同步（例如 iCloud Drive 里的文件夹），不需要付费开发者账号。
- 可以导出和导入 JSON。

## 系统要求

- Mac 版需要 macOS 27.0 或更高版本，iPhone 版需要 iOS 27.0 或更高版本
- Xcode 27
- 界面支持英文和简体中文，跟随系统语言（其他语言显示英文）；词条里的简释和翻译始终是中文

## 从源码构建

1. 下载代码，先确认能编译。这一步不需要 Apple 账号：

   ```bash
   git clone https://github.com/Renato-GH/r-flashcards.git
   cd r-flashcards
   xcodebuild build -project R_Flashcards.xcodeproj -scheme R_Flashcards \
     -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
   ```

2. 要运行 App，先在 `Config.xcconfig` 旁边新建 `Local.xcconfig`，写上你自己的 Team 和 bundle ID（Git 会忽略这个文件），再用 Xcode 打开 `R_Flashcards.xcodeproj`。

   ```
   DEVELOPMENT_TEAM = 你的 Team ID
   APP_BUNDLE_ID = com.yourname.R-Flashcards
   ```

3. 选择 **My Mac** 或你的 iPhone，然后运行。

设置好签名后，常用操作可以用 `build.sh`：

```bash
./build.sh          # 构建 macOS 和 iOS 模拟器版本
./build.sh test     # 在 macOS 上运行测试
./build.sh install  # 构建 Mac 版并复制到 /Applications
IOS_DEVICE_UDID='<你的 iPhone UDID>' ./build.sh ios   # 构建并安装到 iPhone
```

- `install` 会替换 `/Applications/R_Flashcards.app`。如果改过 bundle ID，也要改 `build.sh` 开头的 `BUNDLE_ID`。
- Mac 版放在 `/Applications` 里，「快捷指令」才能稳定找到它的动作。从 Xcode 运行后如果动作不见了，重新执行 `./build.sh install`。
- 用免费 Apple 账号装到 iPhone 上的 App，7 天后打不开，需要重新安装。这一条和其他限制见 [Apple 的会员资格对比](https://developer.apple.com/support/compare-memberships)。

## 首次设置

### API key

生成词条需要 OpenAI 或 DeepSeek 的 key，在「设置 › 生成」里填写。**用量费用由你付给服务商。**

| 服务商 | 用途 | 在哪里填 | 链接 |
|---|---|---|---|
| OpenAI | 生成词条（`gpt-6-luna`，首选）；可选的云端语音 | 设置 › 生成 | [创建 key](https://platform.openai.com/api-keys) · [价格](https://developers.openai.com/api/docs/pricing) |
| DeepSeek | 生成词条（`deepseek-flash`，备用） | 设置 › 生成 | [API 文档](https://api-docs.deepseek.com/api/deepseek-api) · [价格](https://api-docs.deepseek.com/quick_start/pricing) |
| StepFun | 可选的云端语音（`stepaudio-2.5-tts`） | 设置 › 语音 | [Step Plan 语音文档](https://platform.stepfun.ai/docs/en/step-plan/integrations/audio-api) · [音色列表](https://platform.stepfun.ai/docs/en/guide/tts) |

生成词条的服务商可以调整顺序、模型和 Base URL。第一个失败时，App 会改用下一个已启用的服务商。

有些请求不需要你点击就会发出：Mac 版在启动时和每次同步后，会重新核对「未校验」的发音；如果选了云端语音，新词和它的第一条例句会提前合成音频。

### 系统词典（Mac）

打开「词典」App，[在设置里勾选](https://support.apple.com/guide/dictionary/change-dictionary-settings-dicte1f3f2e/mac)下面的词典。只有在那里启用的词典，App 才读得到。

- Oxford Paravia 意大利语–英语词典（两种语言都用）
- 牛津大学出版社合作方的意大利语词典
- 可选：New Oxford American Dictionary、Oxford Dictionary of English

### 同步

在每台设备的「设置 › 更多 › 同步与数据」里，选择 iCloud Drive 中的同一个文件夹。

## 数据去向

这个 App 没有自己的服务器。请求由你的设备用你自己的 key 直接发给你设置的服务商。

- **发给生成词条的服务商（OpenAI 或 DeepSeek）：** 单词、存下的原句、语言偏好；在 Mac 上还有系统词典的摘录。首选失败时，同样的内容会发给备用服务商。App 会要求 OpenAI 不保存响应。
- **只有选了云端语音，才发给语音服务商（OpenAI 或 StepFun）：** 要朗读的单词或句子、音色 ID 和朗读指令。
- **存在本机：** 词条、复习记录、设置和音频缓存。
- **存在钥匙串：** API key。不会写进同步文件夹或导出文件。
- **设置了同步文件夹时，存在该文件夹：** 词条、原句、复习记录、设备名称和云端语音的音频缓存，都是没有加密的普通文件。

如果改了 Base URL，内容会发到你填的地址。各服务商的条款和隐私政策另外适用。

**AI 生成内容：** 释义、翻译和例句由 AI 撰写，云端语音是合成的，都可能出错，App 的词条卡片上也有提示。发音来自词典，不代表词条的其他内容也核对过。

## 已知限制

- 只支持英语和意大利语单词，简释是中文。
- iOS 不能查系统词典。在 iPhone 上添加的词会一直是「未校验」，直到 Mac 同步并核对。
- 指定查哪几本词典用的是 macOS 私有函数。以后的 macOS 版本可能让它失效，App 也不能按现状提交到 App Store。
- 同步不是即时的：App 回到前台时、改动后几秒、或点「立即同步」时才进行。作者实测 iCloud Drive 传输要几分钟到约 25 分钟。
- 系统语音慢不到 0.5×，实际约为 0.56×。
- StepFun 的文档没有把意大利语列为支持的语言。
- 没有学习计划、每日目标和连续打卡，这是有意的取舍。

## 维护说明

这是个人项目，按现状提供。我不保证回复 issue，也不保证持续更新。

## 许可证

[MIT](LICENSE) © 2026 Renato。复习调度使用 [swift-fsrs](https://github.com/open-spaced-repetition/swift-fsrs)（MIT），详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
