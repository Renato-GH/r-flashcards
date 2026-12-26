//
//  DisplaySettingsTests.swift
//  界面字号设置与语义字体
//

import Testing
import Foundation
@testable import R_Flashcards

@MainActor
struct DisplaySettingsTests {
    private func makeSettings() -> (AppSettings, UserDefaults) {
        let defaults = UserDefaults(suiteName: "tests.display.\(UUID().uuidString)")!
        return (AppSettings(defaults: defaults), defaults)
    }

    @Test func defaultsToConfiguredSize() {
        let (settings, _) = makeSettings()
        #expect(settings.fontSize == AppConfig.Display.defaultFontSize)
    }

    @Test func clampsAndRoundsManualInput() {
        let (settings, _) = makeSettings()
        settings.fontSize = 9
        #expect(settings.fontSize == AppConfig.Display.minimumFontSize)
        settings.fontSize = 99
        #expect(settings.fontSize == AppConfig.Display.maximumFontSize)
        settings.fontSize = 18.6
        #expect(settings.fontSize == 19)
        settings.fontSize = .nan
        #expect(settings.fontSize == AppConfig.Display.defaultFontSize)
    }

    @Test func persistsAcrossInstances() {
        let (settings, defaults) = makeSettings()
        settings.fontSize = 20
        #expect(AppSettings(defaults: defaults).fontSize == 20)
    }

    /// 手动输入越界或带小数：保存的是钳制后的值，重启后一致
    @Test func clampedManualInputIsPersisted() {
        let (settings, defaults) = makeSettings()
        settings.fontSize = 99
        #expect(AppSettings(defaults: defaults).fontSize == AppConfig.Display.maximumFontSize)
        settings.fontSize = 18.6
        #expect(AppSettings(defaults: defaults).fontSize == 19)
    }

    @Test func storedOutOfRangeValueIsClampedOnLoad() {
        let (_, defaults) = makeSettings()
        defaults.set(3.0, forKey: "display.fontSize")
        #expect(AppSettings(defaults: defaults).fontSize == AppConfig.Display.minimumFontSize)
    }

    @Test func stepsStopAtBounds() {
        let (settings, _) = makeSettings()
        settings.fontSize = AppConfig.Display.maximumFontSize
        #expect(!settings.canIncreaseFontSize)
        settings.increaseFontSize()
        #expect(settings.fontSize == AppConfig.Display.maximumFontSize)
        settings.fontSize = AppConfig.Display.minimumFontSize
        #expect(!settings.canDecreaseFontSize)
        settings.decreaseFontSize()
        #expect(settings.fontSize == AppConfig.Display.minimumFontSize)
        settings.increaseFontSize()
        #expect(settings.fontSize == AppConfig.Display.minimumFontSize + AppConfig.Display.fontSizeStep)
        settings.resetFontSize()
        #expect(settings.fontSize == AppConfig.Display.defaultFontSize)
    }

    @Test(arguments: AppFont.allCases)
    func everyStyleRespectsMinimum(style: AppFont) {
        #expect(style.size(base: AppConfig.Display.minimumFontSize) >= AppConfig.Display.minimumFontSize)
        #expect(style.size(base: AppConfig.Display.defaultFontSize) >= AppConfig.Display.minimumFontSize)
    }

    @Test func stylesKeepHierarchyAtDefaultSize() {
        let base = AppConfig.Display.defaultFontSize
        #expect(AppFont.largeTitle.size(base: base) > AppFont.title.size(base: base))
        #expect(AppFont.title.size(base: base) > AppFont.body.size(base: base))
        #expect(AppFont.body.size(base: base) == base)
        #expect(AppFont.caption.size(base: base) < AppFont.body.size(base: base))
        // 次要文字与正文同号（只靠颜色区分）
        #expect(AppFont.callout.size(base: base) == base)
        #expect(AppFont.subheadline.size(base: base) == base)
    }
}
