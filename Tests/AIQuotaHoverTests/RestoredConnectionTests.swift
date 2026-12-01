import AppKit
import SwiftUI
import Testing
import ViewInspector
@testable import AIQuotaHover

private actor RestoredFetchGate {
    var requests = 0
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        requests += 1
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { released = true; continuation?.resume(); continuation = nil }
}

@MainActor @Suite(.serialized)
struct RestoredConnectionTests {
    @Test func completedCardDoesNotWaitForOtherProviders() async throws {
        let box = try TestSandbox(), slow = RestoredFetchGate()
        await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["chatgpt", "cursor"]), automaticallyRefresh: false,
                                      environment: .init(fetch: { desc, _ in
                if desc.id == "cursor" { await slow.wait() }
                return .success(ViewTests.quota(desc.id))
            }))
            defer { model.stop() }
            let refresh = Task { await model.refresh(force: true) }
            for _ in 0..<100 {
                if model.items.first(where: { $0.id == "chatgpt" })?.isPending == false { break }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            #expect(model.items.first(where: { $0.id == "chatgpt" })?.isPending == false)
            #expect(model.connectionState(for: "chatgpt") == nil)
            #expect(model.connectionState(for: "cursor")?.isBusy == true)
            await slow.release()
            await refresh.value
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["AIQUOTA_RESTORE_UI_DIR"] != nil))
    func renderSharedLoadingState() async throws {
        _ = NSApplication.shared
        let box = try TestSandbox()
        try await box.run { _ in
            let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["AIQUOTA_RESTORE_UI_DIR"]))
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let prefs = ModelFlowTests.prefs(box, enabled: ["chatgpt", "cursor", "qoder", "dsh", "glm"])
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false)
            defer { model.stop() }
            for (theme, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                for page in ["dashboard", "settings", "add", "account", "key"] {
                    model.isShowingSettings = page != "dashboard"
                    model.settingsPage = page == "add" ? "add" : "settings"
                    model.focusedProviderID = page == "account" ? "chatgpt" : (page == "key" ? "glm" : nil)
                    let view = QuotaPanelView(viewModel: model, onTogglePin: {})
                        .environment(\.colorScheme, scheme)
                    let host = NSHostingView(rootView: view)
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 336, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentView = host
                    host.setFrameSize(host.fittingSize)
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(nanoseconds: 100_000_000)
                    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let png = try #require(bitmap.representation(using: .png, properties: [:]))
                    #expect(png.count > 1000)
                    try png.write(to: output.appendingPathComponent("\(page)-\(theme).png"))
                    window.close()
                }
            }
        }
    }

    @Test(arguments: ["cursor", "workbuddy", "qoder", "qwenwork", "dsh", "copilot", "volcark", "glm", "minimax", "kimi"])
    func automaticCardsReuseOneConnectionCheckFlow(id: String) async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let desc = try #require(ProviderCatalog.byID[id])
            let prefs = ModelFlowTests.prefs(box, enabled: [id])
            if let key = desc.primarySecretKey { prefs.setCredential("retained-fixture", for: key, immediate: true) }
            let retained = prefs.credentials
            let outcomes: [FetchOutcome] = [.success(ViewTests.quota(id)), .authExpired("expired"), .unconfigured("missing"), .transientFailure("offline"), .needsKeychainAuth("permission")]
            for outcome in outcomes {
                var logins = 0
                let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(
                    fetch: { _, credentials in
                        #expect(credentials == retained)
                        return outcome
                    }, webLogin: { _, _, _, _ in logins += 1 }, clientURL: { _ in URL(fileURLWithPath: "/fixture.app") }, openClient: { _ in true }))
                defer { model.stop() }
                model.removeItemFromPanel(id)
                model.addItemToPanel(id)
                let pending = try #require(model.items.first)
                #expect(model.connectionState(for: id)?.isBusy == true)
                #expect(pending.actionButtonTitle == "读取额度…")
                #expect(!pending.actionSymbolName.isEmpty)
                model.performCardAction(pending)
                #expect(!model.isShowingSettings)
                model.openSettings(focusing: id)
                let view = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
                #expect(view.findAll(DesktopConnectionProgress.self).count == 1)
                #expect(view.findAll(ViewType.ProgressView.self).count == 1)
                #expect(model.connectionState(for: id)?.detail.contains("已有登录或配置") == true)
                if pending.kind == "balance" {
                    let bar = try BalanceWideBar(item: pending, onAction: {}).inspect()
                    #expect(bar.findAll(ViewType.ProgressView.self).count == 1)
                    #expect(bar.findAll(ViewType.Button.self).isEmpty)
                }
                await model.refresh(force: true)
                #expect(model.connectionState(for: id) == nil)
                #expect(prefs.credentials == retained)
                #expect(logins == 0)
                let result = try #require(model.items.first)
                switch outcome {
                case .success: #expect(!result.isPending)
                case .transientFailure: #expect(result.actionKind == "retry")
                case .needsKeychainAuth: #expect(result.actionKind == "auth_desktop")
                case .authExpired: #expect(result.windowLabel == "过期")
                case .unconfigured:
                    #expect(result.actionKind != "check_quota")
                    #expect(result.isPending)
                }
            }
        }
    }

    @Test(arguments: ["codex", "web", "expired", "missing", "network"])
    func chatGPTReaddChecksExistingLoginBeforeOfferingLogin(source: String) async throws {
        let box = try TestSandbox(), gate = RestoredFetchGate()
        if source == "codex" {
            try box.json(".codex/auth.json", ["tokens": ["access_token": "local-fixture", "account_id": "fixture-account"]])
        }
        let replies: [HTTPFixture.Reply] = source == "expired" ? [.init(status: 401)]
            : source == "network" ? [.init(error: URLError(.timedOut))]
            : [.json(["rate_limit": ["limit_reached": false]])]
        try await box.run(replies) { http in
            let prefs = ModelFlowTests.prefs(box, enabled: ["chatgpt"])
            if ["web", "expired", "network"].contains(source) {
                prefs.setCredential("web-fixture", for: "chatgptWebToken", immediate: true)
            }
            var logins = 0
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(
                fetch: { desc, credentials in
                    await gate.wait()
                    return await PublicBalanceProviders.fetch(for: desc, credentials: credentials)
                }, webLogin: { _, _, _, _ in logins += 1 }, clientURL: { _ in URL(fileURLWithPath: "/fixture.app") }, openClient: { _ in true }))
            defer { model.stop() }
            model.items = [ViewTests.quota("chatgpt")]
            model.removeItemFromPanel("chatgpt")
            model.openAddAgentCatalog()
            let catalog = try InlineSettingsView(viewModel: model).inspect()
            try catalog.find(ViewType.Button.self, where: { try $0.accessibilityIdentifier() == "add-provider-chatgpt" }).tap()
            let pending = try #require(model.items.first)
            #expect(pending.actionButtonTitle != "立即登录")
            #expect(model.connectionState(for: "chatgpt")?.isBusy == true)
            let tile = try QuotaBentoTile(item: pending, now: Date(), onAction: {}, desktopConnectionState: model.connectionState(for: "chatgpt")).inspect()
            #expect(tile.findAll(ViewType.ProgressView.self).count == 1)
            for page in ["add", "settings"] {
                model.focusedProviderID = page == "settings" ? "chatgpt" : nil
                model.settingsPage = page
                let view = try InlineSettingsView(viewModel: model).inspect()
                #expect(view.findAll(DesktopConnectionProgress.self).count == 1)
                #expect(!view.findAll(ViewType.Button.self).contains { (try? $0.labelView().text().string()) == "登录" })
            }
            let refresh = Task { await model.refresh(force: true) }
            for _ in 0..<100 where await gate.requests == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
            #expect(await gate.requests == 1)
            #expect(model.connectionState(for: "chatgpt")?.isBusy == true)
            await gate.release()
            await refresh.value
            let result = try #require(model.items.first)
            #expect(model.connectionState(for: "chatgpt") == nil)
            #expect(logins == 0)
            if ["codex", "web"].contains(source) {
                #expect(!result.isPending)
                #expect(result.actionKind == nil)
                #expect(http.requests.count == 1)
                #expect(http.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer \(source == "codex" ? "local-fixture" : "web-fixture")")
            } else {
                #expect(result.actionKind == (source == "network" ? "retry" : "login_chatgpt"))
                #expect(http.requests.count == (source == "missing" ? 0 : 1))
            }
            #expect(prefs.credential(for: "chatgptWebToken") == (["web", "expired", "network"].contains(source) ? "web-fixture" : ""))
        }
    }
}
