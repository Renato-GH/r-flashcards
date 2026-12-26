//
//  GenerationPrompt.swift
//  R-Flashcards
//
//  生成 prompt（promptVersion = AppConfig.LLM.promptVersion）。
//  要点：
//  至少 1 条例句；短语动词 pos = verb 且 isPhrasalVerb = true；词典摘录是权威来源，同形异义词结合原句选词条；
//  fromDictionary 只在 IPA（英语）/ 音节标注（意大利语）抄自摘录时为 true；禁止输出 CEFR、难度、同义词等字段。
//  修改 prompt 内容时必须递增 AppConfig.LLM.promptVersion。
//

import Foundation

nonisolated enum GenerationPrompt {
    static var version: Int { AppConfig.LLM.promptVersion }

    static func system(for mode: GenerationRequest.Mode) -> String {
        switch mode {
        case .full: fullSystem
        case .enrichPronunciation: enrichSystem
        }
    }

    static func user(for request: GenerationRequest) -> String {
        var lines: [String] = []
        lines.append("Input: \(request.inputText)")
        lines.append("Context sentence: \(request.contextSentence.flatMap { $0.isBlank ? nil : $0 } ?? "(none)")")
        lines.append("Language hint: \(request.languageHint?.rawValue ?? "(none)")")
        if request.dictionaryExcerpts.isEmpty {
            lines.append("Dictionary excerpts: (none)")
        } else {
            lines.append("Dictionary excerpts (authoritative; each tagged with its dictionary):")
            for (i, e) in request.dictionaryExcerpts.enumerated() {
                lines.append("[\(i + 1)] dictionary: \(e.dictionaryName ?? "(unknown)") | headword: \(e.headword)")
                lines.append(e.text)
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 完整生成

    private static let fullSystem = """
    You build lexical entries for a personal vocabulary memory system. Languages: English (en) and Italian (it).
    Output only the raw JSON object that follows the JSON schema exactly (no markdown code fences, no extra text). Rules:

    Language and lemma
    - Decide the language from the input and the context sentence. The language hint is weak: use it only when the input alone is ambiguous AND there is no context sentence.
    - lemma: the canonical dictionary form (went -> go; children -> child; better -> good or well depending on context; mani -> mano). If a dictionary excerpt shows a cross-reference like "→ go", use the target.
    - Multi-word phrases keep their full form as lemma (put up with, look forward to).

    Dictionary excerpts
    - Dictionary excerpts are authoritative. When they conflict with your own knowledge, follow the dictionary (IPA for English, stress and syllabification for Italian, part of speech, gender, plural).
    - An excerpt may describe a different homograph or a different language (e.g. Italian "camera" vs English "camera", "pesca" peach vs fishing, "ancora" anchor vs again). Use the context sentence to pick the matching entry; ignore excerpts that do not match the word as used.
    - pronunciation.fromDictionary = true only if the IPA (English) or syllabification (Italian) you output was copied from a provided excerpt; otherwise false.

    Part of speech
    - pos is one of the schema values. Phrasal verbs (put up with, get over, look forward to) use pos = "verb" with english.isPhrasalVerb = true, english.baseVerb = the verb, english.particle = the particle(s) (e.g. "up with"). Use "phrase" only for idioms that are not verbs.

    Senses
    - 1 to 3 senses, most common first. definition in the TARGET language (English words: English; Italian words: Italian), one concise sentence. glossZh: one short Simplified Chinese gloss.
    - If a context sentence is given, set matchesCapture = true only on the sense used in that sentence and put that sense first. With no context sentence, matchesCapture = false for all senses.

    Examples
    - At least 1 and at most 3 natural example sentences that contain the word (English: prefer spoken and work contexts). translationZh in Simplified Chinese.
    - Do not repeat the context sentence; the app adds it itself.

    Pronunciation
    - English: ipaUS and ipaUK (no slashes or brackets), syllabification = null.
    - Italian: never output IPA. syllabification in Italian dictionary notation with stress accents and middle dots (e.g. ṣvi·lùp·po, cà·me·ra), ipaUS = null, ipaUK = null.

    Language profiles
    - english: object only for English words (baseVerb and particle are empty strings when not a phrasal verb); null for Italian.
    - italian: object only for Italian words; null for English. gender is required for nouns (masculine / feminine); number; pluralForm when it exists; verbNotes only for irregular or high-frequency changes, otherwise null. No full conjugation tables.

    Morphology
    - variants: inflected forms that may appear in text (plurals, verb forms, comparatives). notes: short, may be empty.

    Forbidden
    - Never output CEFR levels, difficulty ratings, synonyms, antonyms, learner level or study advice. Do not add pronunciation teaching or linking rules.
    """

    // MARK: - 词典补正（只关注发音 / 词性 / 阴阳性 / 复数）

    private static let enrichSystem = """
    You verify the pronunciation and grammar facts of a word for a personal vocabulary memory system. Languages: English (en) and Italian (it).
    Output only the raw JSON object that follows the JSON schema exactly (no markdown code fences, no extra text), but only these fields matter: language, lemma, pos, pronunciation, english, italian (gender, number, pluralForm).
    Rules:
    - Dictionary excerpts are authoritative. Extract English IPA, Italian stress and syllabification, part of speech, gender and plural from them. If excerpts describe several homographs, use the context sentence to pick the matching one.
    - pronunciation.fromDictionary = true only if the IPA (English) or syllabification (Italian) was copied from a provided excerpt.
    - English: ipaUS and ipaUK (no slashes), syllabification = null. Italian: never output IPA; syllabification in Italian dictionary notation (e.g. ṣvi·lùp·po), ipaUS = null, ipaUK = null.
    - Phrasal verbs: pos = "verb", english.isPhrasalVerb = true with baseVerb and particle.
    - italian: gender required for nouns. english / italian: null for the other language.
    - Keep the other fields minimal: exactly 1 sense (short definition in the target language, short Simplified Chinese glossZh, matchesCapture = false), exactly 1 short example, morphology.variants may be empty, notes empty.
    - Never output CEFR levels, difficulty ratings, synonyms or antonyms.
    """
}
