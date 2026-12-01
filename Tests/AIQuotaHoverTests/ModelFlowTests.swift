import Foundation
import Testing
@testable import AIQuotaHover

actor FetchGate {
    var requests = 0
    var continuation: CheckedContinuation<Void, Never>?
    func wait() async { requests += 1; await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
}

@MainActor @Suite(.serialized)
struct ModelFlowTests {
    static func prefs(_ box: TestSandbox, enabled: [String]) -> AppPreferences {
        let prefs = AppPreferences(defaults: box.defaults)
        for id in ProviderCatalog.defaultOrder { prefs.setProviderEnabled(id, enabled.contains(id)) }
        return prefs
    }
    static func settle(_ done: () -> Bool) async throws {
        for _ in 0..<200 { if done() { return }; try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(done())
    }

    @Test func refreshMapsEveryOutcomeAndRetainsOnlyValidStaleData() async throws {
        let box = try TestSandbox()
        await box.run { _ in
            let prefs = Self.prefs(box, enabled: ["qoder", "cursor", "qwenwork", "dsh", "minimax", "kimi", "gemini"])
            let env = QuotaViewModel.Environment(fetch: { desc, _ in
                switch desc.id {
                case "qoder": return .success(ViewTests.quota("qoder"))
                case "cursor", "kimi": return .transientFailure("network")
                case "qwenwork": return .needsKeychainAuth("permission")
                case "dsh": return .authExpired("expired")
                default: return .unconfigured("missing")
                }
            })
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: env)
            defer { model.stop() }
            model.items.append(ViewTests.quota("cursor"))
            await model.refresh(force: true)
            #expect(model.items.count == 7)
            #expect(model.items.first { $0.id == "cursor" }?.isStale == true)
            #expect(model.items.first { $0.id == "kimi" }?.isPending == true)
            #expect(model.items.first { $0.id == "qwenwork" }?.actionKind == "auth_desktop")
            #expect(model.items.first { $0.id == "dsh" }?.windowLabel == "过期")
            #expect(model.lastUpdated != nil)
            #expect(!model.isRefreshing)
            await model.refreshIfStale(maxAge: 30)
            prefs.setCredential("fixture", for: "deepseek")
            await model.refresh(force: true)
            #expect(model.items.first { $0.id == "dsh" }?.name == "DeepSeek")
            for id in ProviderCatalog.defaultOrder { prefs.setProviderEnabled(id, false) }
            await model.refresh(force: true)
            #expect(model.items.isEmpty)
        }
    }

    @Test func manualResultWinsAgainstInFlightBackgroundRequest() async throws {
        let box = try TestSandbox(), gate = FetchGate()
        try await box.run { _ in
            let prefs = Self.prefs(box, enabled: ["cursor"])
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(fetch: { _, _ in
                await gate.wait(); return .authExpired("old request")
            }))
            defer { model.stop() }
            let task = Task { await model.refresh(force: false) }
            while await gate.requests == 0 { await Task.yield() }
            #expect(model.isRefreshing)
            await model.refresh(force: false)
            model.applyInteractiveLoginResult(ViewTests.quota("cursor"), refreshOthers: false)
            await gate.release()
            await task.value
            #expect(model.items.count == 1)
            #expect(model.items[0].remainingPercent == 42)
            #expect(!model.items[0].isPending)
            prefs.setProviderEnabled("cursor", false)
            await model.refresh(force: true)
            #expect(model.items.isEmpty)
        }
    }

    @Test func desktopAuthorizationShowsBothPhasesAndRetainsRetryErrors() async throws {
        let box = try TestSandbox()
        for outcome in [FetchOutcome.success(ViewTests.quota("qoder")), .needsKeychainAuth("denied"), .authExpired("expired"), .unconfigured("missing"), .transientFailure("offline")] {
            try await box.run { _ in
                let prefs = Self.prefs(box, enabled: ["qoder"])
                let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, desktopController: .init(authorize: { _ in "available" }, fetch: { _ in outcome }))
                model.items = [ViewTests.quota("qoder", pending: true)]
                defer { model.stop() }
                var released = 0, shown = 0
                model.onReleaseKeyFocus = { released += 1 }
                model.onEnsurePanelVisible = { shown += 1 }
                model.authorizeDesktopKeychain(preferredID: "qoder")
                #expect(model.connectionState(for: "qoder") == .authorizing)
                #expect(model.isPerformingModalAction)
                model.authorizeDesktopKeychain(preferredID: "qoder")
                try await Self.settle { model.connectionState(for: "qoder")?.isBusy != true }
                #expect(!model.isPerformingModalAction)
                #expect(released == 1)
                #expect(shown == 2)
                #expect(model.items[0].isPending == (outcomeKind(outcome) != "success"))
                model.authorizeDesktopKeychain(preferredID: "unsupported")
            }
        }
    }

    @Test func geminiPermissionAndPageWaitLeadToResultOrRetryHint() async throws {
        let box = try TestSandbox()
        for scenario in ["success", "cancel", "error", "disabled"] {
            try await box.run { _ in
                var trusted = false, reads = 0, activated = 0
                let prefs = Self.prefs(box, enabled: scenario == "disabled" ? [] : ["gemini"])
                let controller = GeminiSyncController(isTrusted: { trusted }, requestPermission: { trusted = true }, read: {
                    reads += 1
                    if scenario == "cancel" { throw CancellationError() }
                    if scenario == "error" || reads == 1 { throw GeminiDesktopQuota.ReadError.openLimits }
                    return try GeminiDesktopQuota.parse(["Current usage", "20% used", "Weekly limit", "50% used"], at: Date())
                }, pause: {}, readAttempts: 2)
                let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, geminiController: controller, environment: .init(fetch: { _, _ in .unconfigured("fixture") }, openGemini: { activated += 1 }))
                defer { model.stop() }
                model.syncGemini(); model.syncGemini()
                #expect(model.readingGemini == (scenario != "disabled"))
                try await Self.settle { !model.readingGemini }
                if scenario == "success" {
                    #expect(model.items.first?.remainingPercent == 50)
                    #expect(model.geminiSyncHint == nil)
                    await model.refresh(force: true)
                    #expect(model.items.first?.remainingPercent == 50)
                } else if scenario == "error" { #expect(model.geminiSyncHint == GeminiDesktopQuota.ReadError.openLimits.rawValue) }
                else if scenario == "cancel" { #expect(model.geminiSyncHint == nil) }
                else { #expect(model.items.isEmpty) }
                #expect(activated == (["cancel", "disabled"].contains(scenario) ? 0 : 1))
            }
        }
    }

    @Test func claudeConnectionStatesAndMissingInstallation() async throws {
        let box = try TestSandbox()
        for scenario in ["success", "bad", "no-cli", "disabled"] {
            try await box.run { _ in
                let prefs = Self.prefs(box, enabled: scenario == "disabled" ? [] : ["claude"])
                let service = ClaudeCLIService(defaults: box.defaults, findBinary: { "fixture" }, probeDirectory: { box.home }, execute: { req in
                    if req.terminal { return (0, ClaudeCLITests.usage) }
                    return (0, scenario == "bad" ? "invalid" : #"{"loggedIn":true,"authMethod":"claude.ai"}"#)
                })
                var urls: [URL] = []
                let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, claudeService: service, environment: .init(openURL: { urls.append($0) }, findExecutable: { _ in scenario == "no-cli" ? nil : "fixture" }))
                defer { model.stop() }
                model.connectClaude(); model.connectClaude()
                try await Self.settle { model.connectionState(for: "claude")?.isBusy != true }
                if scenario == "success" {
                    #expect(model.items.first?.remainingPercent == 19)
                    await model.refresh(force: true)
                    #expect(model.claudeRefreshState == nil)
                    #expect(model.items.first?.remainingPercent == 19)
                } else if scenario == "disabled" { #expect(model.items.isEmpty) }
                else { #expect(model.connectionState(for: "claude")?.isBusy == false) }
                if scenario == "no-cli" { #expect(urls == [ClaudeCLIService.setupURL, ClaudeCLIService.setupURL]) }
                model.cancelClaudeConnection()
            }
        }
    }

    @Test func cardActionsDispatchWithoutLaunchingExternalApps() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let prefs = Self.prefs(box, enabled: ["cursor", "copilot"])
            var urls: [URL] = [], logins: [WebLoginProvider] = []
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(openURL: { urls.append($0) }, fetch: { _, _ in .unconfigured("fixture") }, ghToken: { "fixture-gh" }, webLogin: { provider, _, _, callback in logins.append(provider); callback(ViewTests.quota("cursor")) }))
            defer { model.stop() }
            model.items = [ViewTests.quota("cursor", pending: true), ViewTests.quota("copilot", pending: true)]
            for action in ["setup_agy", "connect_copilot", "open_settings", "retry", "unknown", "open_app", "login_cursor"] {
                var item = ViewTests.quota("cursor", pending: true); item.actionKind = action
                model.performCardAction(item)
            }
            try await Self.settle { prefs.credential(for: "copilotToken") == "fixture-gh" }
            #expect(urls == [AntigravityQuota.setupURL])
            #expect(logins == [.cursor])
            #expect(prefs.isProviderEnabled("copilot"))
            prefs.setCredential("", for: "copilotToken", immediate: true)
            let missing = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(ghToken: { nil }))
            missing.connectCopilotViaGHCLI()
            try await Self.settle { missing.focusedProviderID == "copilot" }
            missing.stop()
        }
    }
}
