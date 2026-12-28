//
//  SystemVoicePicker.swift
//  R-Flashcards
//
//  系统音色选择（premium > enhanced > default）；英语可授权 Personal Voice
//

import SwiftUI
import AVFoundation

struct SystemVoicePicker: View {
    let language: Language
    @Binding var voiceID: String
    @State private var voices: [SystemVoiceInfo] = []
    @State private var personalVoiceStatus = SystemSpeechEngine.personalVoiceAuthorizationStatus

    var body: some View {
        AppPicker("Voice", selection: $voiceID, current: currentTitle) {
            Text("Automatic (best available)").tag("")
            ForEach(voices) { voice in
                Text(Self.label(voice)).tag(voice.id)
            }
        }
        .task { voices = SystemSpeechEngine.voices(for: language) }
        if language == .en && personalVoiceStatus != .authorized {
            Button("Allow Personal Voice") {
                Task {
                    personalVoiceStatus = await SystemSpeechEngine.requestPersonalVoiceAuthorization()
                    voices = SystemSpeechEngine.voices(for: language)
                }
            }
            .disabled(personalVoiceStatus == .denied || personalVoiceStatus == .unsupported)
        }
    }

    private var currentTitle: String {
        guard !voiceID.isEmpty else { return String(localized: "Automatic (best available)") }
        return voices.first { $0.id == voiceID }.map(Self.label) ?? voiceID
    }

    private static func label(_ v: SystemVoiceInfo) -> String {
        if v.isPersonalVoice { return String(localized: "\(v.name) (Personal Voice)") }
        switch v.quality {
        case .premium: return String(localized: "\(v.name) (Premium, \(v.language))")
        case .enhanced: return String(localized: "\(v.name) (Enhanced, \(v.language))")
        case .default: return String(localized: "\(v.name) (\(v.language))")
        }
    }
}
