import AppKit
import SwiftUI
import Testing
@testable import AIQuotaHover

@MainActor @Suite(.serialized)
struct NativeViewTests {
    @Test func nativeLayoutRendersDashboardAndSettingsInBothThemes() async throws {
        _ = NSApplication.shared
        let box = try TestSandbox()
        try await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: ["glm", "kimi", "dsh", "gemini"])
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false)
            defer { model.stop() }
            model.items = [ViewTests.quota("glm", status: "critical"), ViewTests.quota("kimi", pending: true), ViewTests.quota("gemini"), BalancePolicy.makeBalanceItem(id: "dsh", name: "DSH", amount: 20, currency: "CNY", subtitle: "fixture")]
            var bitmaps: [Data] = []
            for scheme in [ColorScheme.light, .dark] {
                for page in ["dashboard", "add", "settings"] {
                    model.isShowingSettings = page != "dashboard"
                    model.settingsPage = page
                    let host = NSHostingView(rootView: QuotaPanelView(viewModel: model, onTogglePin: {}).environment(\.colorScheme, scheme))
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 336, height: 540), styleMask: .borderless, backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentView = host
                    defer { window.close() }
                    host.setFrameSize(host.fittingSize)
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(nanoseconds: 40_000_000)
                    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let data = try #require(bitmap.representation(using: .png, properties: [:]))
                    #expect(host.bounds.width == 336)
                    #expect(host.bounds.height > 100)
                    #expect(data.count > 1000)
                    bitmaps.append(data)
                }
            }
            #expect(Set(bitmaps).count == 6)
        }
    }
}
