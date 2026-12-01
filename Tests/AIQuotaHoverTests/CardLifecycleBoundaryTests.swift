import SwiftUI
import WebKit
import Testing
import ViewInspector
@testable import AIQuotaHover

@MainActor @Suite(.serialized)
struct CardLifecycleBoundaryTests {
    @Test func headerDoesNotClaimSyncingAfterInitialFailure() async throws {
        let box = try TestSandbox()
        await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["glm"]), automaticallyRefresh: false, environment: .init(fetch: { _, _ in .transientFailure("offline") }))
            defer { model.stop() }
            model.isRefreshing = true
            #expect(model.relativeUpdateText() == "同步中…")
            model.isRefreshing = false
            await model.refresh(force: true)
            #expect(model.relativeUpdateText() == "尚未同步")
        }
    }
    @Test(arguments: [false, true])
    func concurrentAccountEditRejectsBothCredentialAndQuotaFromVerification(clipboard: Bool) async throws {
        let box = try TestSandbox(), gate = DispatchSemaphore(value: 0)
        var reply = HTTPFixture.Reply.json(["isUnlimited": true]); reply.deliveryGate = gate
        reply.headers = ["Set-Cookie": "WorkosCursorSessionToken=candidate; Path=/; Secure"]
        try await box.run([reply]) { http in
            let prefs = ModelFlowTests.prefs(box, enabled: ["cursor"])
            prefs.setCredential("old", for: "cursorCookie", immediate: true)
            let h = WebLoginTests.Harness()
            h.clipboard = "WorkosCursorSessionToken=candidate"
            h.cookies = [HTTPCookie(properties: [.name: "WorkosCursorSessionToken", .value: "candidate", .domain: "cursor.com", .path: "/"])!]
            let login = WebLoginController(preferences: prefs, environment: h.environment)
            var results = 0, phase: DesktopConnectionState?
            login.presentLogin(for: .cursor, onState: { phase = $0 }) { _ in results += 1 }
            defer { gate.signal(); login.tearDownWebView(restorePreviousApp: false) }
            let check = Task { if clipboard { login.handleClipboardFallback() } else { await login.checkSessionIfOnTargetHost() } }
            for _ in 0..<100 where http.requests.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
            #expect(!http.requests.isEmpty)
            prefs.setCredential("new-account", for: "cursorCookie", immediate: true)
            gate.signal(); await check.value
            try await ModelFlowTests.settle { if case .failed = phase { return true }; return false }
            #expect(results == 0)
            #expect(prefs.credential(for: "cursorCookie") == "new-account")
            let requests = http.requests.count
            await login.checkSessionIfOnTargetHost()
            login.handleClipboardFallback()
            try await Task.sleep(nanoseconds: 20_000_000)
            #expect(http.requests.count == requests)
            #expect(results == 0)
            #expect(prefs.credential(for: "cursorCookie") == "new-account")
        }
    }

    @Test func explicitSwitchClearsWebSessionButReaddingNeverRequestsSwitch() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            var switches: [Bool] = []
            let prefs = ModelFlowTests.prefs(box, enabled: ["chatgpt"])
            prefs.setCredential("retained", for: "chatgptWebToken", immediate: true)
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(webLogin: { _, switching, _, _ in switches.append(switching) }))
            defer { model.stop() }
            model.items = [ViewTests.quota("chatgpt")]
            model.openSettings(focusing: "chatgpt")
            try InlineSettingsView(viewModel: model).inspect().find(button: "换号").tap()
            #expect(switches == [true])
            model.removeItemFromPanel("chatgpt"); model.addItemToPanel("chatgpt")
            #expect(switches == [true])
            #expect(prefs.credential(for: "chatgptWebToken") == "retained")
            let h = WebLoginTests.Harness(), login = WebLoginController(preferences: prefs, environment: h.environment)
            login.presentLogin(for: .chatgpt, switchAccount: true) { _ in }
            defer { login.tearDownWebView(restorePreviousApp: false) }
            #expect(h.web.loaded.isEmpty)
            try await ModelFlowTests.settle { !h.web.loaded.isEmpty }
            #expect(prefs.credential(for: "chatgptWebToken") == "retained")
        }
    }

    @Test func desktopLaunchFailureAndLegacyMissingClientHaveVisibleRecovery() async throws {
        let box = try TestSandbox()
        try box.json(".config/ai-quota-hover/snapshot-cache.json", ["updatedAt": "2026-11-29T00:00:00Z", "items": [["id": "qoder", "name": "Qoder", "kind": "quota", "remainingPercent": -1, "remainingText": "--", "status": "pending", "isStale": false, "actionKind": "open_app"]]])
        await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: ["qoder"])
            let missing = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(clientURL: { _ in nil }))
            #expect(missing.items.first?.windowLabel == "未安装")
            #expect(missing.items.first?.actionKind == nil)
            missing.openProviderClient("qoder")
            #expect(missing.connectionState(for: "qoder") == .failed("未找到客户端，请先安装并登录"))
            missing.stop()
            var launches = 0
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(clientURL: { _ in URL(fileURLWithPath: "/fixture.app") }, openClient: { _ in launches += 1; return launches > 1 }))
            defer { model.stop() }
            model.items = [ViewTests.quota("qoder")]
            model.openProviderClient("qoder")
            #expect(model.connectionState(for: "qoder") == .failed("客户端启动失败，请检查安装后重试"))
            model.performCardAction(model.items[0])
            #expect(launches == 2)
            #expect(model.connectionState(for: "qoder") == nil)
        }
    }

    @Test func failedInteractiveSwitchDoesNotCommitCandidateCookie() async throws {
        let box = try TestSandbox()
        var first = HTTPFixture.Reply.json([:]); first.headers = ["Set-Cookie": "WorkosCursorSessionToken=rotated-candidate; Path=/; Secure"]
        await box.run([first] + Array(repeating: .init(status: 503), count: 5)) { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: ["cursor"])
            prefs.setCredential("WorkosCursorSessionToken=working-account", for: "cursorCookie", immediate: true)
            let h = WebLoginTests.Harness()
            h.cookies = [HTTPCookie(properties: [.name: "WorkosCursorSessionToken", .value: "candidate", .domain: "cursor.com", .path: "/"])!]
            let login = WebLoginController(preferences: prefs, environment: h.environment)
            defer { login.tearDownWebView(restorePreviousApp: false) }
            login.presentLogin(for: .cursor) { _ in Issue.record("Unexpected successful quota") }
            await login.checkSessionIfOnTargetHost()
            #expect(prefs.credential(for: "cursorCookie") == "WorkosCursorSessionToken=working-account")
        }
    }

    @Test func newAccountFailureCannotDisplayOldAccountBalance() async throws {
        let box = try TestSandbox()
        await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: ["dsh"])
            prefs.setCredential("account-a", for: "deepseek", immediate: true)
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(fetch: { _, _ in .transientFailure("offline") }))
            defer { model.stop() }
            model.applyInteractiveLoginResult(BalancePolicy.makeBalanceItem(id: "dsh", name: "DeepSeek", amount: 123, currency: "CNY", subtitle: "account-a"), refreshOthers: false)
            prefs.setCredential("account-b", for: "deepseek", immediate: true)
            #expect(model.items.first?.isPending == true)
            await model.refresh(force: true)
            #expect(model.items.first?.isPending == true)
            #expect(model.items.first?.actionKind == "retry")
            let relaunched = QuotaViewModel(prefs: prefs, automaticallyRefresh: false)
            defer { relaunched.stop() }
            #expect(relaunched.items.first?.isPending == true)
            #expect(relaunched.items.first?.remainingText != "123")
        }
    }

    @Test func cachedQuotaRetainsValueButShowsLatestFailureReason() async throws {
        let box = try TestSandbox()
        await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["glm"]), automaticallyRefresh: false, environment: .init(fetch: { _, _ in .transientFailure("请求超时，请重试") }))
            defer { model.stop() }
            model.items = [ViewTests.quota("glm")]
            let oldValue = model.items[0].remainingPercent
            await model.refresh(force: true)
            #expect(model.items[0].remainingPercent == oldValue)
            #expect(model.items[0].isStale)
            #expect(model.items[0].subText == "请求超时，请重试")
        }
    }

    @Test func closedLoginHasActionableRetryWithoutFalseLoading() async throws {
        let box = try TestSandbox()
        await box.run { _ in
            var phase: ((DesktopConnectionState?) -> Void)?, attempts = 0
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["chatgpt"]), automaticallyRefresh: false, environment: .init(webLogin: { _, _, state, _ in phase = state; attempts += 1 }))
            defer { model.stop() }
            model.presentWebLogin(for: .chatgpt)
            phase?(nil)
            #expect(model.items[0].actionKind == "login_chatgpt")
            model.performCardAction(model.items[0])
            phase?(.failed("网络不可用")); phase?(nil)
            #expect(model.items[0].actionButtonTitle == "重试")
            #expect(model.connectionState(for: "chatgpt") == nil)
            model.performCardAction(model.items[0])
            #expect(attempts == 3)
            #expect(model.connectionState(for: "chatgpt") == .webLogin)
        }
    }

    @Test func skippedWebProviderPreservesQuotaAfterWindowCloses() async throws {
        let box = try TestSandbox(), gate = LifecycleGate()
        await box.run { _ in
            var phase: ((DesktopConnectionState?) -> Void)?
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["cursor", "glm"]), automaticallyRefresh: false,
                                      environment: .init(fetch: { desc, _ in await gate.wait(); return .success(ViewTests.quota(desc.id)) }, webLogin: { _, _, state, _ in phase = state }))
            defer { model.stop() }
            model.items = [ViewTests.quota("cursor"), ViewTests.quota("glm")]
            model.presentWebLogin(for: .cursor)
            let refresh = Task { await model.refresh(force: true) }
            for _ in 0..<100 where await gate.requests == 0 { try? await Task.sleep(nanoseconds: 10_000_000) }
            phase?(nil)
            await gate.release(); await refresh.value
            #expect(model.items.first(where: { $0.id == "cursor" })?.isPending == false)
            #expect(model.connectionState(for: "cursor") == nil)
        }
    }

    @Test func missingGHTokenLeavesAnActionableCard() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: []), automaticallyRefresh: false, environment: .init(ghToken: { nil }))
            defer { model.stop() }
            model.addItemToPanel("copilot"); model.connectCopilotViaGHCLI()
            try await ModelFlowTests.settle { model.focusedProviderID == "copilot" }
            #expect(model.items.first?.actionKind == "configure_token")
            model.closeInlineSettings()
            model.performCardAction(try #require(model.items.first))
            #expect(model.focusedProviderID == "copilot")
        }
    }

    @Test func offlineLoginNavigationPublishesFailureInsteadOfWaitingForever() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let h = WebLoginTests.Harness(), login = WebLoginController(preferences: AppPreferences(defaults: box.defaults), environment: h.environment)
            var phase: DesktopConnectionState?
            login.presentLogin(for: .chatgpt, onState: { phase = $0 }) { _ in }
            defer { login.tearDownWebView(restorePreviousApp: false) }
            (login as WKNavigationDelegate).webView?(h.web, didFailProvisionalNavigation: nil, withError: URLError(.notConnectedToInternet))
            try await ModelFlowTests.settle { if case .failed = phase { return true }; return false }
        }
    }

    @Test(arguments: ["qoder", "qwenwork"])
    func absentDesktopClientDoesNotOfferAnInertOpenButton(id: String) async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: [id]), automaticallyRefresh: false,
                                      environment: .init(fetch: { _, _ in .unconfigured("未找到客户端") }, clientURL: { _ in nil }))
            defer { model.stop() }
            await model.refresh(force: true)
            model.openSettings(focusing: id)
            let view = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
            #expect(!view.findAll(ViewType.Button.self).contains { (try? $0.labelView().text().string()) == "打开登录" })
            #expect(view.findAll(ViewType.Text.self).contains { (try? $0.string()) == "未安装" })
        }
    }
}
