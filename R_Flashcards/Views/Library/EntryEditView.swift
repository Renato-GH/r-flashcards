//
//  EntryEditView.swift
//  R-Flashcards
//
//  按字段组编辑；保存后把改动过的字段组加入 lockedFields；可解除锁定。
//  解除锁定与其他改动一样在点「保存」时才生效，点「取消」不改变任何东西。
//

import SwiftUI

struct EntryEditView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    let entry: Entry
    let original: EntryContent
    @State private var draft: EntryContent
    @State private var variantsText: String
    @State private var errorMessage: String?
    /// 点了「解除锁定」、保存时才生效的字段组
    @State private var pendingUnlock: Set<ContentFieldGroup> = []

    init(entry: Entry, content: EntryContent) {
        self.entry = entry
        self.original = content
        _draft = State(initialValue: content)
        _variantsText = State(initialValue: content.morphology.variants.joined(separator: ", "))
    }

    var body: some View {
        // 编辑期间词条可能被同步删除：不再访问已删除的对象
        if entry.isAlive {
            editor
        } else {
            DeletedEntryView().toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }

    private var editor: some View {
        NavigationStack {
            Form {
                Section {
                    AppPicker("词性", selection: $draft.pos, current: draft.pos.rawValue) {
                        ForEach(PartOfSpeech.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } header: { lockHeader(.pos, "词性") }

                Section {
                    ForEach($draft.senses, id: \.id) { $sense in
                        let id = sense.id
                        HStack(alignment: .top) {
                            VStack(alignment: .leading) {
                                TextField("释义（\(entry.language.displayName)）", text: $sense.definition, axis: .vertical)
                                TextField("中文简释", text: $sense.glossZh)
                            }
                            deleteButton("删除这条释义") { draft.senses.removeAll { $0.id == id } }
                        }
                    }
                    if draft.senses.count < AppConfig.LLM.maxSenses {
                        Button("添加释义") {
                            let next = (draft.senses.map(\.id).max() ?? 0) + 1
                            draft.senses.append(.init(id: next, definition: "", glossZh: "", register: .neutral, frequency: .common, matchesCapture: false))
                        }
                    }
                } header: { lockHeader(.senses, "释义") }

                Section {
                    ForEach(draft.examples.indices, id: \.self) { i in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading) {
                                TextField("例句", text: exampleBinding(i, \.sentence, default: ""), axis: .vertical)
                                TextField("中文翻译", text: Binding(nonBlank: exampleBinding(i, \.translationZh, default: nil)))
                            }
                            deleteButton("删除这条例句") { if draft.examples.indices.contains(i) { draft.examples.remove(at: i) } }
                        }
                    }
                    if draft.examples.count < AppConfig.LLM.maxExamples {
                        Button("添加例句") { draft.examples.append(.init(sentence: "", translationZh: nil, source: .ai)) }
                    }
                } header: { lockHeader(.examples, "例句") }

                Section {
                    switch entry.language {
                    case .en:
                        optionalField("US IPA", $draft.pronunciation.ipaUS)
                        optionalField("UK IPA", $draft.pronunciation.ipaUK)
                    case .it:
                        optionalField("音节标注", $draft.pronunciation.syllabification)
                    }
                } header: { lockHeader(.pronunciation, "发音") }

                Section {
                    switch entry.language {
                    case .en:
                        let english = Binding(
                            get: { draft.english ?? .init(isPhrasalVerb: false, baseVerb: "", particle: "") },
                            set: { draft.english = $0 })
                        Toggle("短语动词", isOn: english.isPhrasalVerb)
                        if english.wrappedValue.isPhrasalVerb {
                            TextField("Base verb", text: english.baseVerb)
                            TextField("Particle", text: english.particle)
                        }
                    case .it:
                        let italian = Binding(
                            get: { draft.italian ?? .init(gender: nil, number: nil, pluralForm: nil, verbNotes: nil) },
                            set: { draft.italian = $0 })
                        AppPicker("阴阳性", selection: italian.gender, current: Self.genderTitle(italian.gender.wrappedValue)) {
                            Text("—").tag(GrammaticalGender?.none)
                            Text("阳性").tag(GrammaticalGender?.some(.masculine))
                            Text("阴性").tag(GrammaticalGender?.some(.feminine))
                        }
                        AppPicker("数", selection: italian.number, current: Self.numberTitle(italian.number.wrappedValue)) {
                            Text("—").tag(GrammaticalNumber?.none)
                            Text("单数").tag(GrammaticalNumber?.some(.singular))
                            Text("复数").tag(GrammaticalNumber?.some(.plural))
                        }
                        optionalField("复数形式", italian.pluralForm)
                        optionalField("动词提示", italian.verbNotes)
                    }
                } header: { lockHeader(.profile, "语言属性") }

                Section {
                    TextField("变体（逗号分隔）", text: $variantsText)
                    TextField("备注", text: $draft.morphology.notes, axis: .vertical)
                } header: { lockHeader(.morphology, "词形") }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(Color.dangerText)
                }
            }
            .formStyle(.grouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("编辑 \(entry.lemma)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save) }
            }
        }
        #if os(macOS)
        .frame(minWidth: AppConfig.Layout.editorMinWidth, minHeight: AppConfig.Layout.editorMinHeight)
        #endif
    }

    @ViewBuilder
    private func lockHeader(_ group: ContentFieldGroup, _ title: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            if pendingUnlock.contains(group) {
                Button("保留锁定", systemImage: "lock") { pendingUnlock.remove(group) }
                    .appFont(.caption)
                    .help("取消解除锁定")
            } else if entry.lockedFields.contains(group) {
                Button("解除锁定", systemImage: "lock.open") { pendingUnlock.insert(group) }
                    .appFont(.caption)
                    .help("保存后，重新生成和词典补正可以覆盖这一组字段")
            }
        }
        .sectionHeaderFont()
    }

    private static func genderTitle(_ gender: GrammaticalGender?) -> String {
        switch gender {
        case .masculine: "阳性"
        case .feminine: "阴性"
        case nil: "—"
        }
    }

    private static func numberTitle(_ number: GrammaticalNumber?) -> String {
        switch number {
        case .singular: "单数"
        case .plural: "复数"
        case nil: "—"
        }
    }

    /// 按下标取例句字段：删除后旧行在视图更新前仍可能被读到，越界时返回空值而不是崩溃
    private func exampleBinding<T>(_ i: Int, _ keyPath: WritableKeyPath<EntryContent.Example, T>, default value: T) -> Binding<T> {
        Binding(get: { draft.examples.indices.contains(i) ? draft.examples[i][keyPath: keyPath] : value },
                set: { if draft.examples.indices.contains(i) { draft.examples[i][keyPath: keyPath] = $0 } })
    }

    /// 行内删除按钮：macOS 的 Form 没有滑动删除，两个平台统一用显式按钮
    private func deleteButton(_ help: String, action: @escaping () -> Void) -> some View {
        Button(help, systemImage: "minus.circle", role: .destructive, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help(help)
    }

    private func optionalField(_ title: String, _ value: Binding<String?>) -> some View {
        TextField(title, text: Binding(nonBlank: value))
    }

    private func save() {
        var content = draft
        content.morphology.variants = variantsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        content.senses = content.senses.filter { !($0.definition.isBlank && $0.glossZh.isBlank) }
        content.examples = content.examples.filter { !$0.sentence.isBlank }
        if entry.language == .en, content.english?.isPhrasalVerb == false {
            content.english?.baseVerb = ""
            content.english?.particle = ""
        }
        do {
            try EntryActions(services: services).saveEdit(entry, content: content,
                                                          editedGroups: Self.changedGroups(from: original, to: content),
                                                          unlocking: pendingUnlock)
            dismiss()
        } catch {
            errorMessage = "无法保存：\(error)"
        }
    }

    /// 与原内容相比改动过的字段组（只有这些组会被锁定）
    static func changedGroups(from old: EntryContent, to new: EntryContent) -> Set<ContentFieldGroup> {
        var groups: Set<ContentFieldGroup> = []
        if old.senses != new.senses { groups.insert(.senses) }
        if old.examples != new.examples { groups.insert(.examples) }
        if old.pronunciation != new.pronunciation { groups.insert(.pronunciation) }
        if old.pos != new.pos { groups.insert(.pos) }
        if old.english != new.english || old.italian != new.italian { groups.insert(.profile) }
        if old.morphology != new.morphology { groups.insert(.morphology) }
        return groups
    }
}
