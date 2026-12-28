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
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
    }

    private var editor: some View {
        NavigationStack {
            Form {
                Section {
                    AppPicker("Part of Speech", selection: $draft.pos, current: draft.pos.rawValue) {
                        ForEach(PartOfSpeech.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } header: { lockHeader(.pos, "Part of Speech") }

                Section {
                    ForEach($draft.senses, id: \.id) { $sense in
                        let id = sense.id
                        HStack(alignment: .top) {
                            VStack(alignment: .leading) {
                                TextField("Definition (\(entry.language.displayName))", text: $sense.definition, axis: .vertical)
                                TextField("Chinese Gloss", text: $sense.glossZh)
                            }
                            deleteButton("Delete This Definition") { draft.senses.removeAll { $0.id == id } }
                        }
                    }
                    if draft.senses.count < AppConfig.LLM.maxSenses {
                        Button("Add Definition") {
                            let next = (draft.senses.map(\.id).max() ?? 0) + 1
                            draft.senses.append(.init(id: next, definition: "", glossZh: "", register: .neutral, frequency: .common, matchesCapture: false))
                        }
                    }
                } header: { lockHeader(.senses, "Definitions") }

                Section {
                    ForEach(draft.examples.indices, id: \.self) { i in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading) {
                                TextField("Example", text: exampleBinding(i, \.sentence, default: ""), axis: .vertical)
                                TextField("Chinese Translation", text: Binding(nonBlank: exampleBinding(i, \.translationZh, default: nil)))
                            }
                            deleteButton("Delete This Example") { if draft.examples.indices.contains(i) { draft.examples.remove(at: i) } }
                        }
                    }
                    if draft.examples.count < AppConfig.LLM.maxExamples {
                        Button("Add Example") { draft.examples.append(.init(sentence: "", translationZh: nil, source: .ai)) }
                    }
                } header: { lockHeader(.examples, "Examples") }

                Section {
                    switch entry.language {
                    case .en:
                        optionalField("US IPA", $draft.pronunciation.ipaUS)
                        optionalField("UK IPA", $draft.pronunciation.ipaUK)
                    case .it:
                        optionalField("Syllabification", $draft.pronunciation.syllabification)
                    }
                } header: { lockHeader(.pronunciation, "Pronunciation") }

                Section {
                    switch entry.language {
                    case .en:
                        let english = Binding(
                            get: { draft.english ?? .init(isPhrasalVerb: false, baseVerb: "", particle: "") },
                            set: { draft.english = $0 })
                        Toggle("Phrasal Verb", isOn: english.isPhrasalVerb)
                        if english.wrappedValue.isPhrasalVerb {
                            TextField("Base verb", text: english.baseVerb)
                            TextField("Particle", text: english.particle)
                        }
                    case .it:
                        let italian = Binding(
                            get: { draft.italian ?? .init(gender: nil, number: nil, pluralForm: nil, verbNotes: nil) },
                            set: { draft.italian = $0 })
                        AppPicker("Gender", selection: italian.gender, current: Self.genderTitle(italian.gender.wrappedValue)) {
                            Text("—").tag(GrammaticalGender?.none)
                            Text("Masculine").tag(GrammaticalGender?.some(.masculine))
                            Text("Feminine").tag(GrammaticalGender?.some(.feminine))
                        }
                        AppPicker("Number", selection: italian.number, current: Self.numberTitle(italian.number.wrappedValue)) {
                            Text("—").tag(GrammaticalNumber?.none)
                            Text("Singular").tag(GrammaticalNumber?.some(.singular))
                            Text("Plural").tag(GrammaticalNumber?.some(.plural))
                        }
                        optionalField("Plural Form", italian.pluralForm)
                        optionalField("Verb Notes", italian.verbNotes)
                    }
                } header: { lockHeader(.profile, "Grammar") }

                Section {
                    TextField("Variants (separated by commas)", text: $variantsText)
                    TextField("Notes", text: $draft.morphology.notes, axis: .vertical)
                } header: { lockHeader(.morphology, "Word Forms") }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(Color.dangerText)
                }
            }
            .formStyle(.grouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Edit \(entry.lemma)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
        }
        #if os(macOS)
        .frame(minWidth: AppConfig.Layout.editorMinWidth, minHeight: AppConfig.Layout.editorMinHeight)
        #endif
    }

    @ViewBuilder
    private func lockHeader(_ group: ContentFieldGroup, _ title: LocalizedStringKey) -> some View {
        HStack {
            Text(title)
            Spacer()
            if pendingUnlock.contains(group) {
                Button("Keep Locked", systemImage: "lock") { pendingUnlock.remove(group) }
                    .appFont(.caption)
                    .help("Don’t unlock")
            } else if entry.lockedFields.contains(group) {
                Button("Unlock", systemImage: "lock.open") { pendingUnlock.insert(group) }
                    .appFont(.caption)
                    .help("After you save, regeneration and dictionary corrections can overwrite these fields")
            }
        }
        .sectionHeaderFont()
    }

    private static func genderTitle(_ gender: GrammaticalGender?) -> String {
        switch gender {
        case .masculine: String(localized: "Masculine")
        case .feminine: String(localized: "Feminine")
        case nil: "—"
        }
    }

    private static func numberTitle(_ number: GrammaticalNumber?) -> String {
        switch number {
        case .singular: String(localized: "Singular")
        case .plural: String(localized: "Plural")
        case nil: "—"
        }
    }

    /// 按下标取例句字段：删除后旧行在视图更新前仍可能被读到，越界时返回空值而不是崩溃
    private func exampleBinding<T>(_ i: Int, _ keyPath: WritableKeyPath<EntryContent.Example, T>, default value: T) -> Binding<T> {
        Binding(get: { draft.examples.indices.contains(i) ? draft.examples[i][keyPath: keyPath] : value },
                set: { if draft.examples.indices.contains(i) { draft.examples[i][keyPath: keyPath] = $0 } })
    }

    /// 行内删除按钮：macOS 的 Form 没有滑动删除，两个平台统一用显式按钮
    private func deleteButton(_ help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(help, systemImage: "minus.circle", role: .destructive, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help(help)
    }

    private func optionalField(_ title: LocalizedStringKey, _ value: Binding<String?>) -> some View {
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
            errorMessage = String(localized: "Couldn’t save: \(String(describing: error))")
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
