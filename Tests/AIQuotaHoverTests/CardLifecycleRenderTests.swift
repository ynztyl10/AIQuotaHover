import AppKit
import SwiftUI
import Testing
@testable import AIQuotaHover

@MainActor @Suite(.serialized)
struct CardLifecycleRenderTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AIQUOTA_CARD_UI_DIR"] != nil))
    func sharedLoadingAndFailureRenderAcrossProviders() async throws {
        _ = NSApplication.shared
        let box = try TestSandbox(), gate = LifecycleGate()
        try await box.run { _ in
            let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["AIQUOTA_CARD_UI_DIR"]))
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let ids = ["chatgpt", "gemini", "copilot", "qoder", "dsh", "glm"]
            var webPhase: ((DesktopConnectionState?) -> Void)?
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ids), automaticallyRefresh: false,
                                      desktopController: .init(authorize: { _ in await gate.wait(); return "available" }, fetch: { _ in .authExpired("请在客户端重新登录") }),
                                      geminiController: .init(isTrusted: { true }, requestPermission: {}, read: { await gate.wait(); throw GeminiDesktopQuota.ReadError.openLimits }, pause: {}, readAttempts: 1),
                                      environment: .init(fetch: { _, _ in await gate.wait(); return .transientFailure("网络暂时不可用，请重试") }, ghToken: { await gate.wait(); return nil }, webLogin: { _, _, state, _ in webPhase = state }, openGemini: {}, clientURL: { _ in URL(fileURLWithPath: "/fixture.app") }, openClient: { _ in true }))
            defer { model.stop(); Task { await gate.release() } }
            model.presentWebLogin(for: .chatgpt)
            model.syncGemini()
            model.connectCopilotViaGHCLI()
            model.authorizeDesktopKeychain(preferredID: "qoder")
            let refresh = Task { await model.refresh(force: true) }
            for stage in ["loading", "failure"] {
                if stage == "failure" {
                    await gate.release(); await refresh.value
                    webPhase?(.failed("登录页面加载失败，请检查网络后重试"))
                    try await ModelFlowTests.settle { ids.allSatisfy { model.connectionState(for: $0)?.isBusy != true } }
                }
                for (theme, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                    for page in ["dashboard", "gemini"] {
                        model.isShowingSettings = page != "dashboard"
                        model.settingsPage = "settings"
                        model.focusedProviderID = page == "gemini" ? "gemini" : nil
                        let host = NSHostingView(rootView: QuotaPanelView(viewModel: model, onTogglePin: {}).environment(\.colorScheme, scheme))
                        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 336, height: 650), styleMask: .borderless, backing: .buffered, defer: false)
                        window.isReleasedWhenClosed = false
                        window.contentView = host
                        host.setFrameSize(host.fittingSize)
                        host.layoutSubtreeIfNeeded()
                        try await Task.sleep(nanoseconds: 100_000_000)
                        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                        host.cacheDisplay(in: host.bounds, to: bitmap)
                        let png = try #require(bitmap.representation(using: .png, properties: [:]))
                        #expect(png.count > 1000)
                        try png.write(to: output.appendingPathComponent("\(stage)-\(page)-\(theme).png"))
                        window.close()
                    }
                }
            }
        }
    }
}
