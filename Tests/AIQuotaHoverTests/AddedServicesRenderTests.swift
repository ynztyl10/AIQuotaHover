import AppKit
import SwiftUI
import Testing
@testable import AIQuotaHover

/// Native rendering evidence using synthetic accounts; never activates a window.
@MainActor @Suite(.serialized)
struct AddedServicesRenderTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AIQUOTA_UI_EVIDENCE_DIR"] != nil))
    func renderNativeSettingsInBothAppearances() async throws {
        _ = NSApplication.shared
        let box = try TestSandbox()
        try await box.run { _ in
            let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["AIQUOTA_UI_EVIDENCE_DIR"]))
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let prefs = ModelFlowTests.prefs(box, enabled: ["qoder", "gemini", "glm"])
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false)
            defer { model.stop() }
            model.items = [ViewTests.quota("glm")]
            for (theme, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                for page in ["settings", "add"] {
                    model.settingsPage = page
                    let view = InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan })
                        .padding(12).frame(width: 336)
                        .background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.97))
                        .environment(\.colorScheme, scheme)
                    let host = NSHostingView(rootView: view)
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 336, height: 520), styleMask: .borderless, backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentView = host
                    host.setFrameSize(host.fittingSize)
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(nanoseconds: 100_000_000)
                    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let png = try #require(bitmap.representation(using: .png, properties: [:]))
                    #expect(host.bounds.width == 336)
                    #expect(host.bounds.height > 150)
                    #expect(png.count > 1000)
                    try png.write(to: output.appendingPathComponent("\(page)-\(theme).png"))
                    window.close()
                }
            }
        }
    }
}
