import SwiftUI
import Testing
import ViewInspector
@testable import AIQuotaHover

actor LifecycleGate {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var requests = 0
    func wait() async { requests += 1; if released { return }; await withCheckedContinuation { waiters.append($0) } }
    func release() { released = true; let pending = waiters; waiters = []; pending.forEach { $0.resume() } }
}

@MainActor @Suite(.serialized)
struct CardLifecycleAuditTests {
    static let automaticIDs = ["chatgpt", "cursor", "workbuddy", "qoder", "qwenwork", "dsh", "copilot", "volcark", "glm", "minimax", "kimi", "antigravity"]

    @Test(arguments: ["qoder", "qwenwork"])
    func expiredDesktopSessionOpensClientRatherThanRepeatingKeychainAuthorization(id: String) async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            var authorizations = 0
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: [id]), automaticallyRefresh: false,
                                      desktopController: .init(authorize: { _ in authorizations += 1; return "available" }, fetch: { _ in .authExpired("请在客户端重新登录") }),
                                      environment: .init(openURL: { _ in }, clientURL: { _ in URL(fileURLWithPath: "/fixture.app") }, openClient: { _ in true }))
            defer { model.stop() }
            model.authorizeDesktopKeychain(preferredID: id)
            try await ModelFlowTests.settle { model.connectionState(for: id)?.isBusy != true }
            #expect(model.items.first?.actionKind == "open_app")
            for page in ["add", "settings"] {
                model.settingsPage = page; model.focusedProviderID = page == "settings" ? id : nil
                let view = try InlineSettingsView(viewModel: model, scanProvider: { InteractionTests.installed }).inspect()
                try view.find(button: "打开登录").tap()
                #expect(authorizations == 1)
            }
        }
    }

    @Test func webAttemptCallbacksCannotClearANewLoginAndClosePreservesCredentials() async throws {
        let box = try TestSandbox()
        await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: ["cursor"])
            prefs.setCredential("retained", for: "cursorCookie", immediate: true)
            var states: [(DesktopConnectionState?) -> Void] = [], results: [(QuotaItem) -> Void] = []
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(fetch: { _, _ in .authExpired("old") }, webLogin: { _, _, state, result in states.append(state); results.append(result) }))
            defer { model.stop() }
            model.presentWebLogin(for: .cursor)
            states[0](.failed("offline"))
            await model.refresh(force: true)
            #expect(model.connectionState(for: "cursor") == .failed("offline"))
            model.presentWebLogin(for: .cursor)
            states[0](nil); results[0](ViewTests.quota("cursor"))
            #expect(model.connectionState(for: "cursor") == .webLogin)
            states[1](nil)
            #expect(model.connectionState(for: "cursor") != .webLogin)
            #expect(prefs.credential(for: "cursorCookie") == "retained")
        }
    }

    @Test func geminiPermissionAndUsageWaitHaveSharedProgressTitles() {
        for state in [DesktopConnectionState.accessibilityPermission, .waitingForUsagePage, .checkingLocalLogin, .webLogin] {
            #expect(state.isBusy)
            #expect(!state.detail.isEmpty)
            #expect(state.title.hasSuffix("…"))
        }
    }

    @Test(arguments: automaticIDs)
    func retryPublishesLoadingInCardAndAccountPage(id: String) async throws {
        let box = try TestSandbox(), gate = LifecycleGate()
        try await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: [id]), automaticallyRefresh: false,
                                      environment: .init(fetch: { _, _ in await gate.wait(); return .transientFailure("offline") }))
            defer { model.stop() }
            var old = ViewTests.quota(id, pending: true); old.actionKind = "retry"
            model.items = [old]
            let request = Task { await model.refresh(force: true) }
            for _ in 0..<100 where await gate.requests == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
            #expect(model.connectionState(for: id)?.isBusy == true)
            model.openSettings(focusing: id)
            let view = try InlineSettingsView(viewModel: model, scanProvider: { InteractionTests.installed }).inspect()
            #expect(view.findAll(DesktopConnectionProgress.self).count == 1)
            #expect(!view.findAll(ViewType.Button.self).contains { (try? $0.labelView().text().string()) == "重试" })
            await gate.release(); await request.value
            #expect(model.connectionState(for: id)?.isBusy != true)
            #expect(model.items.first?.actionKind == "retry")
        }
    }

    @Test(arguments: ["remove-readd", "account-change", "unchanged"])
    func staleBackgroundCookieCannotOverwriteRetainedCredentials(change: String) async throws {
        let box = try TestSandbox(), gate = LifecycleGate()
        await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: ["cursor"])
            prefs.setCredential("original", for: "cursorCookie", immediate: true)
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(fetch: { _, _ in
                await gate.wait()
                await PublicBalanceProviders.saveRotatedCookie("cursorCookie", "old-request-cookie")
                return .success(ViewTests.quota("cursor"))
            }))
            defer { model.stop() }
            let request = Task { await model.refresh(force: true) }
            for _ in 0..<100 where await gate.requests == 0 { try? await Task.sleep(nanoseconds: 10_000_000) }
            if change == "remove-readd" { model.removeItemFromPanel("cursor"); model.addItemToPanel("cursor") }
            else if change == "account-change" { prefs.setCredential("new-account", for: "cursorCookie", immediate: true) }
            await gate.release(); await request.value
            #expect(prefs.credential(for: "cursorCookie") == (change == "remove-readd" ? "original" : (change == "account-change" ? "new-account" : "old-request-cookie")))
            if change == "account-change" { #expect(model.items.first?.isPending == true) }
        }
    }

    @Test(arguments: ProviderCatalog.defaultOrder)
    func everyCardRetainsBothCredentialsAndConfigurationRoute(id: String) async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: [id])
            let desc = try #require(ProviderCatalog.byID[id])
            for key in [desc.primarySecretKey, desc.secondarySecretKey].compactMap({ $0 }) { prefs.setCredential("retained-\(key)", for: key, immediate: true) }
            let before = prefs.credentials
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false)
            defer { model.stop() }
            let panel = try QuotaPanelView(viewModel: model, onTogglePin: {}).inspect()
            let configure = try #require(desc.kind == "balance" ? panel.find(BalanceWideBar.self).actualView().onConfigure : panel.find(QuotaBentoTile.self).actualView().onConfigure)
            configure()
            #expect(model.focusedProviderID == id)
            let account = try InlineSettingsView(viewModel: model).inspect()
            #expect(account.findAll(BrandBadge.self).count == 1)
            #expect(account.findAll(ViewType.TextField.self).isEmpty == (desc.keyPlaceholder == nil))
            try account.find(button: "移除").tap()
            #expect(!prefs.isProviderEnabled(id))
            #expect(prefs.credentials == before)
            model.addItemToPanel(id)
            #expect(model.items.count == 1)
            #expect(prefs.credentials == before)
        }
    }

    @Test(arguments: [WebLoginProvider.chatgpt, .cursor, .workbuddy, .deepseek])
    func webLoginProgressFailureAndCloseAreSharedWithCards(provider: WebLoginProvider) async throws {
        let box = try TestSandbox()
        await box.run(Array(repeating: .init(status: 503), count: 4)) { _ in
            let id = provider == .deepseek ? "dsh" : provider.rawValue
            let prefs = ModelFlowTests.prefs(box, enabled: [id])
            prefs.setCredential("retained-account", for: provider.secretStorageKey, immediate: true)
            let h = WebLoginTests.Harness()
            h.cookies = [HTTPCookie(properties: [.name: "WorkosCursorSessionToken", .value: "fixture", .domain: provider.startURL.host!, .path: "/"])!]
            let login = WebLoginController(preferences: prefs, environment: h.environment)
            var phases: [DesktopConnectionState?] = []
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(webLogin: { provider, switchAccount, state, success in
                login.presentLogin(for: provider, switchAccount: switchAccount, onState: { phases.append($0); state($0) }, onSuccess: success)
            }, cancelWebLogin: { login.cancelLogin(forProviderID: $0) }))
            defer { login.tearDownWebView(restorePreviousApp: false); model.stop() }
            model.presentWebLogin(for: provider)
            #expect(model.connectionState(for: id) == .webLogin)
            await login.checkSessionIfOnTargetHost()
            #expect(phases.contains(.restoringConnection))
            if case .failed = model.connectionState(for: id) {} else { Issue.record("Missing failed verification") }
            #expect(model.items.first?.actionButtonTitle == "重试")
            #expect(prefs.credential(for: provider.secretStorageKey) == "retained-account")
            model.removeItemFromPanel(id)
            model.addItemToPanel(id)
            #expect(model.connectionState(for: id)?.isBusy == true)
            #expect(prefs.credential(for: provider.secretStorageKey) == "retained-account")
            #expect(login.statusText == nil)
        }
    }

    @Test func readdingClaudeReusesSubscriptionWithoutInvokingLogin() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            var logins = 0
            let service = ClaudeCLIService(defaults: box.defaults, findBinary: { "fixture" }, probeDirectory: { box.home }, execute: { invocation in
                if invocation.login { logins += 1 }
                if invocation.arguments == ["auth", "status"] { return (0, #"{"loggedIn":true,"authMethod":"claude.ai"}"#) }
                return (0, ClaudeCLITests.usage)
            })
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["claude"]), automaticallyRefresh: false,
                                      claudeService: service, environment: .init(findExecutable: { _ in "fixture" }))
            defer { model.stop() }
            model.removeItemFromPanel("claude"); model.addItemToPanel("claude"); model.connectClaude()
            #expect(model.connectionState(for: "claude")?.isBusy == true)
            try await ModelFlowTests.settle { model.items.first?.isPending == false }
            #expect(logins == 0)
            #expect(model.items.first?.remainingPercent == 19)
        }
    }

    @Test func geminiSyncStateIsVisibleOutsideTheDashboard() async throws {
        let box = try TestSandbox(), gate = LifecycleGate()
        try await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["gemini"]), automaticallyRefresh: false,
                                      geminiController: .init(isTrusted: { true }, requestPermission: {}, read: {
                await gate.wait(); throw GeminiDesktopQuota.ReadError.openLimits
            }, pause: {}, readAttempts: 1), environment: .init(openGemini: {}))
            defer { model.stop() }
            model.syncGemini()
            #expect(model.connectionState(for: "gemini")?.isBusy == true)
            for page in ["add", "settings"] {
                model.settingsPage = page; model.focusedProviderID = page == "settings" ? "gemini" : nil
                let view = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
                #expect(view.findAll(DesktopConnectionProgress.self).count == 1)
            }
            await gate.release()
            try await ModelFlowTests.settle { !model.readingGemini }
            if case .failed = model.connectionState(for: "gemini") {} else { Issue.record("Missing sync failure state") }
        }
    }

    @Test func deepSeekInvalidAPIKeyOffersKeyEditingInsteadOfWebLogin() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: ["dsh"])
            prefs.setCredential("retained-api-key", for: "deepseek", immediate: true)
            var logins = 0
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(fetch: { _, _ in .authExpired("API Key 无效") }, webLogin: { _, _, _, _ in logins += 1 }))
            defer { model.stop() }
            await model.refresh(force: true)
            let item = try #require(model.items.first)
            #expect(item.actionKind == "open_settings")
            model.performCardAction(item)
            #expect(logins == 0)
            #expect(model.focusedProviderID == "dsh")
        }
    }
}
