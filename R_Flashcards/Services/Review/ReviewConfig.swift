//
//  ReviewConfig.swift
//  R-Flashcards
//
//  复习模块内部常量。
//

import Foundation

nonisolated enum ReviewConfig {
    /// 挖空占位符：固定长度，不暴露原词长度
    static let clozePlaceholder = "＿＿＿"
    /// P 朗读 / ⇧P 慢速朗读的档位
    static let normalSpeed: PlaybackSpeed = .normal
    static let slowSpeed: PlaybackSpeed = .half
    /// 背面各段之间的间距
    static let sectionSpacing: CGFloat = 16
}
