# R-Flashcards

**English** | [简体中文](README.zh-CN.md)

Spaced-repetition flashcards for Mac and iPhone, made for Chinese speakers learning English and Italian. Save a word, optionally with the sentence you found it in: an LLM writes the card, and on the Mac the macOS system dictionaries supply the reference for pronunciation and grammar.

It suits people who already have their own API key and are comfortable building an app in Xcode.

<p>
  <img src="docs/images/library.png" alt="Library with an open entry" width="100%">
  <img src="docs/images/card-front.png" alt="Card front with a cloze sentence" width="49%">
  <img src="docs/images/card-back.png" alt="Card back with the answer" width="49%">
</p>

## Features

**Dictionary-backed cards (Mac)**

- The app looks up each word in the macOS system dictionaries and gives the excerpts to the LLM as the authority on pronunciation, part of speech, gender and plural.
- A pronunciation counts as dictionary-sourced only if the app finds it in the excerpt text. Otherwise the card is marked **Unverified**.
- English cards show US and UK IPA. Italian cards show syllables and stress (such as `cà·me·ra`) instead of IPA.
- Each card has one to three senses, defined in English or Italian with a short Chinese gloss, plus up to three example sentences.

**Capture**

- Quick add inside the app, with an optional sentence and source.
- A Shortcuts action, "Add to R-Flashcards", usable from the iPhone share sheet or a Mac keyboard shortcut.
- A macOS Services menu item for selected text.

**Review**

- FSRS-6 scheduling with three answers: **Forgot**, **Hazy** and **Remembered**.
- If you saved a sentence, the card front is that sentence with the word blanked out.
- Full keyboard control on the Mac, and undo for the last answer.

**Read aloud**

- System voices by default, including Personal Voice for English.
- Optional cloud voices: OpenAI Realtime or StepFun, where you can enter your own voice ID.
- 1×, 0.75× and 0.5× playback.

**Editing and data**

- Edit any part of a card. Edited parts are locked and are not overwritten when you regenerate.
- Sync through a folder you choose, such as one in iCloud Drive. No paid developer account is needed.
- JSON export and import.

## Requirements

- macOS 27.0 or later for the Mac app; iOS 27.0 or later for the iPhone app
- Xcode 27
- The interface is in English and Simplified Chinese, and follows the system language (any other language falls back to English). Glosses and translations on the cards are always in Chinese.

## Build from source

1. Get the code and check that it compiles. This needs no Apple account:

   ```bash
   git clone https://github.com/Renato-GH/r-flashcards.git
   cd r-flashcards
   xcodebuild build -project R_Flashcards.xcodeproj -scheme R_Flashcards \
     -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
   ```

2. To run the app, create `Local.xcconfig` next to `Config.xcconfig` with your own team and bundle ID. Git ignores this file. Then open `R_Flashcards.xcodeproj` in Xcode.

   ```
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   APP_BUNDLE_ID = com.yourname.R-Flashcards
   ```

3. Select **My Mac** or your iPhone and run.

After signing is set up, `build.sh` wraps the common tasks:

```bash
./build.sh          # build for macOS and the iOS Simulator
./build.sh test     # run the tests on macOS
./build.sh install  # build the Mac app and copy it to /Applications
IOS_DEVICE_UDID='<your iPhone UDID>' ./build.sh ios   # build and install on an iPhone
```

- `install` replaces `/Applications/R_Flashcards.app`. If you changed the bundle identifier, change `BUNDLE_ID` at the top of `build.sh` too.
- The Shortcuts app may only list the Mac action when the app is in `/Applications`. If it disappears after running from Xcode, run `./build.sh install` again.
- With a free Apple account, apps installed on an iPhone stop opening after 7 days and must be reinstalled. See [Apple's membership comparison](https://developer.apple.com/support/compare-memberships) for this and other limits.

## Setup

### API keys

Creating cards needs an OpenAI or DeepSeek key. Enter it in **Settings › Generation**. **You pay the provider for what you use.**

| Provider | Used for | Where to enter the key | Links |
|---|---|---|---|
| OpenAI | Cards (`gpt-6-luna`, first choice); optional voices | Settings › Generation | [Keys](https://platform.openai.com/api-keys) · [Pricing](https://developers.openai.com/api/docs/pricing) |
| DeepSeek | Cards (`deepseek-flash`, backup) | Settings › Generation | [API docs](https://api-docs.deepseek.com/api/deepseek-api) · [Pricing](https://api-docs.deepseek.com/quick_start/pricing) |
| StepFun | Optional voices (`stepaudio-2.5-tts`) | Settings › Voices | [Step Plan audio docs](https://platform.stepfun.ai/docs/en/step-plan/integrations/audio-api) · [Voices](https://platform.stepfun.ai/docs/en/guide/tts) |

You can change the order, model and base URL of the card providers. If the first one fails, the app tries the next one that is enabled.

Some requests happen without a tap: the Mac app rechecks unverified pronunciations at launch and after each sync, and if you choose a cloud voice, audio for each new word and its first example is prepared in advance.

### System dictionaries (Mac)

Open the Dictionary app and [enable these in its settings](https://support.apple.com/guide/dictionary/change-dictionary-settings-dicte1f3f2e/mac). The app only reads dictionaries that are enabled there.

- Oxford Paravia Italian–English dictionary (used for both languages)
- The Italian dictionary from an Oxford University Press affiliate
- Optional: New Oxford American Dictionary, Oxford Dictionary of English

### Sync

In **Settings › More › Sync and Data**, choose the same iCloud Drive folder on each device.

## Where your data goes

The app has no server of its own. Requests go straight from your device to the providers you set up, using your own keys.

- **To the card provider (OpenAI or DeepSeek):** the word, the saved sentence, your language preference and, on the Mac, excerpts from the system dictionaries. If the first provider fails, the same content goes to the backup. The app asks OpenAI not to store responses.
- **To the voice provider (OpenAI or StepFun), only if you choose a cloud voice:** the word or sentence being read, the voice ID and reading instructions.
- **On your device:** cards, review history, settings and cached audio.
- **In the Keychain:** API keys. They are never written to the sync folder or to exports.
- **In your sync folder, if you set one:** cards, saved sentences, review history, device names and cached cloud audio, as ordinary unencrypted files.

If you change a base URL, the content goes to that address instead. Each provider's own terms and privacy policy apply.

**AI-generated content:** definitions, translations and example sentences are written by AI, and cloud voices are synthetic. They can be wrong, and the app says so on each card. A dictionary-sourced pronunciation does not mean the rest of the card has been checked.

## Known limitations

- Only English and Italian words, with Chinese glosses.
- iOS has no system dictionary lookup. Words added on an iPhone stay unverified until a Mac syncs and checks them.
- Choosing specific dictionaries relies on private macOS functions. They may stop working in a future macOS version, and the app can't be submitted to the App Store as is.
- Sync is not instant. It runs when the app becomes active, shortly after a change, or when you tap **Sync Now**. In the author's tests, iCloud Drive took from a few minutes to about 25 minutes.
- System voices can't go as slow as 0.5×; they play at about 0.56×.
- StepFun's docs don't list Italian as a supported language.
- No learning plans, daily goals or streaks. This is by design.

## Maintenance

This is a personal project, provided as is. I may not reply to issues or keep updating it.

## License

[MIT](LICENSE) © 2026 Renato. Review scheduling uses [swift-fsrs](https://github.com/open-spaced-repetition/swift-fsrs) (MIT); see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
