//
//  ServicesMenuProvider.swift
//  R-Flashcards
//
//  macOS 服务菜单「Add to R-Flashcards」。
//  菜单项在 Resources/Info-Services.plist 的 NSServices 中声明；
//  App 启动完成时（AppDelegate）设置 `NSApp.servicesProvider`，不依赖窗口出现。
//

#if os(macOS)
import AppKit

final class ServicesMenuProvider: NSObject {
    private let capture: () -> any CaptureService

    /// 延迟取用，保证总是调用 AppServices 当前的收词实现
    init(capture: @escaping () -> any CaptureService) {
        self.capture = capture
    }

    /// 选择器名与 NSServices 中的 `NSMessage = addToFlashcards` 对应
    @objc func addToFlashcards(_ pboard: NSPasteboard, userData: String?, error errorOut: AutoreleasingUnsafeMutablePointer<NSString?>) {
        do {
            try handle(pboard.string(forType: .string) ?? "")
        } catch {
            errorOut.pointee = ServicesMenuProvider.errorMessage(error) as NSString
        }
    }

    /// 服务菜单收到的文本：只做「接收 → 入库」，不弹窗
    @discardableResult
    func handle(_ text: String) throws -> CaptureResult {
        try capture().capture(text: text, context: CaptureContext(sourceType: .service))
    }

    nonisolated static func errorMessage(_ error: any Error) -> String {
        if let error = error as? CaptureError { return error.localizedDescription }
        return String(localized: "Couldn’t add to R-Flashcards: \(error.localizedDescription)")
    }
}
#endif
