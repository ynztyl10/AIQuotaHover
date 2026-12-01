import SwiftUI
import Testing
import ViewInspector
@testable import AIQuotaHover

@MainActor @Suite(.serialized)
struct AddedServicesTests {
    private func makeModel(_ box: TestSandbox) -> QuotaViewModel {
        let prefs = AppPreferences(defaults: box.defaults)
        for id in ProviderCatalog.defaultOrder { prefs.setProviderEnabled(id, false) }
        prefs.setProviderEnabled("glm", true)
        prefs.setCredential("fixture-key", for: ProviderCatalog.byID["glm"]!.primarySecretKey!, immediate: true)
        let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false)
        model.items = [ViewTests.quota("glm")]
        return model
    }

    @Test func dashboardRemovalKeepsCredentials() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let model = makeModel(box)
            defer { model.stop() }
            let tile = try QuotaPanelView(viewModel: model, onTogglePin: {}).inspect().find(QuotaBentoTile.self).actualView()
            let remove = try #require(tile.onRemove)
            remove()
            #expect(!model.prefs.isProviderEnabled("glm"))
            #expect(model.items.isEmpty)
            #expect(model.prefs.credential(for: ProviderCatalog.byID["glm"]!.primarySecretKey) == "fixture-key")
        }
    }

    @Test(arguments: [true, false])
    func catalogRemovalIsImmediateWithOrWithoutQuota(loaded: Bool) async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let model = makeModel(box)
            defer { model.stop() }
            model.settingsPage = "add"
            if !loaded {
                model.items = [ViewTests.quota("glm", pending: true)]
                model.prefs.setCredential("", for: ProviderCatalog.byID["glm"]!.primarySecretKey!, immediate: true)
            }
            let view = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
            #expect(view.findAll(ViewType.Text.self).contains { (try? $0.string()) == "已添加" })
            try view.find(button: "移除").tap()
            #expect(!model.prefs.isProviderEnabled("glm"))
            #expect(model.items.isEmpty)
        }
    }

    @Test func savedCredentialDoesNotPretendQuotaWasRead() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let model = makeModel(box)
            defer { model.stop() }
            model.items = []
            model.settingsPage = "add"
            let view = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
            let texts = view.findAll(ViewType.Text.self).compactMap { try? $0.string() }
            #expect(texts.contains("已添加"))
            #expect(texts.contains("待查询"))
            #expect(!texts.contains { $0.contains("已启用") || $0 == "100%" || $0 == "已连接" })
        }
    }

    @Test func removingAnOpenEditorReleasesFocusAndReaddingReusesCredentials() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let model = makeModel(box)
            defer { model.stop() }
            model.openSettings(focusing: "glm")
            var releases = 0
            model.onReleaseKeyFocus = { releases += 1 }
            let view = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
            #expect(view.findAll(ViewType.TextField.self).count == 1)
            try view.find(button: "移除").tap()
            #expect(releases == 1)
            #expect(model.items.isEmpty)
            model.openAddAgentCatalog()
            let catalog = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
            try catalog.find(ViewType.Button.self, where: { try $0.accessibilityIdentifier() == "add-provider-glm" }).tap()
            #expect(model.prefs.isProviderEnabled("glm"))
            #expect(model.prefs.credential(for: ProviderCatalog.byID["glm"]!.primarySecretKey) == "fixture-key")
            let readded = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
            #expect(readded.findAll(ViewType.TextField.self).isEmpty)
            #expect(readded.findAll(ViewType.Text.self).contains { (try? $0.string()) == "已添加" })
        }
    }

    @Test func emptyDashboardUsesAdditionTerminology() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let model = makeModel(box)
            defer { model.stop() }
            model.removeItemFromPanel("glm")
            let view = try QuotaPanelView(viewModel: model, onTogglePin: {}).inspect()
            #expect(view.findAll(ViewType.Text.self).contains { (try? $0.string()) == "还没有添加额度卡片" })
        }
    }

    @Test func readdingCopilotKeepsSavedAccountAndImmediatelyShowsPlaceholder() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: [])
            prefs.setCredential("saved-account", for: "copilotToken", immediate: true)
            var reads = 0
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(ghToken: { reads += 1; return "other-account" }))
            defer { model.stop() }
            let scan = LocalAppScanResult(installedIDs: [], hasCodexAuth: false, hasClaudeCodeCreds: false, hasCopilotToken: false, hasGHCLI: true, hasDSHDesktopApp: false)
            let view = try InlineSettingsView(viewModel: model, scanProvider: { scan }).inspect()
            try view.find(ViewType.Button.self, where: { try $0.accessibilityIdentifier() == "add-provider-copilot" }).tap()
            #expect(model.items.contains { $0.id == "copilot" && $0.isPending })
            for _ in 0..<10 { await Task.yield() }
            #expect(reads == 0)
            #expect(prefs.credential(for: "copilotToken") == "saved-account")
        }
    }

    @Test func removedCopilotCannotBeReaddedByAnOldTokenRequest() async throws {
        let box = try TestSandbox(), gate = FetchGate()
        await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: ["copilot"])
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(ghToken: { await gate.wait(); return "late-token" }))
            defer { model.stop() }
            model.connectCopilotViaGHCLI()
            while await gate.requests == 0 { await Task.yield() }
            model.removeItemFromPanel("copilot")
            await gate.release()
            for _ in 0..<10 { await Task.yield() }
            #expect(!prefs.isProviderEnabled("copilot"))
            #expect(prefs.credential(for: "copilotToken").isEmpty)
            #expect(model.items.isEmpty)
        }
    }

    @Test(arguments: [true, false])
    func removedWebLoginResultIsIgnoredEvenAfterReadding(readd: Bool) async throws {
        let box = try TestSandbox()
        await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: ["cursor"])
            var callback: ((QuotaItem) -> Void)?
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(fetch: { _, _ in .unconfigured("fixture") }, webLogin: { _, _, _, result in callback = result }))
            defer { model.stop() }
            var item = ViewTests.quota("cursor", pending: true)
            item.actionKind = "login_cursor"
            model.items = [item]
            model.performCardAction(item)
            #expect(callback != nil)
            model.removeItemFromPanel("cursor")
            if readd { prefs.setProviderEnabled("cursor", true) }
            callback?(ViewTests.quota("cursor"))
            #expect(model.items.isEmpty)
        }
    }

    @Test func expiredCookieShowsLoginInsteadOfPretendingItIsReady() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: ["cursor"])
            prefs.setCredential("expired-cookie", for: "cursorCookie", immediate: true)
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false)
            defer { model.stop() }
            model.items = [QuotaItem(id: "cursor", name: "Cursor", kind: "quota", windowLabel: "过期", remainingPercent: -1, remainingText: "--", subText: "登录过期", resetsAt: nil, status: "pending", actionKind: "login_cursor")]
            for page in ["add", "settings"] {
                model.focusedProviderID = page == "settings" ? "cursor" : nil
                model.settingsPage = page
                let view = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
                let texts = view.findAll(ViewType.Text.self).compactMap { try? $0.string() }
                #expect(texts.contains("登录过期"))
                #expect(!texts.contains("待查询"))
                #expect(texts.contains(page == "add" ? "立即登录" : "登录"))
            }
        }
    }

    @Test func pendingStatusesExplainTheNextStep() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            for (id, expected) in [("qoder", "未安装"), ("gemini", "待同步"), ("claude", "待登录"), ("cursor", "待登录"), ("antigravity", "待接入"), ("glm", "待配置"), ("copilot", "待配置"), ("dsh", "待登录")] {
                let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: [id]), automaticallyRefresh: false,
                                          environment: .init(fetch: { _, _ in .unconfigured("fixture") }))
                defer { model.stop() }
                if model.connectionState(for: id)?.isBusy == true { await model.refresh(force: true) }
                model.openSettings(focusing: id)
                let view = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
                #expect(view.findAll(ViewType.Text.self).contains { (try? $0.string()) == expected }, "\(id)")
            }
        }
    }

    @Test func connectingCatalogKeepsRemovalAvailable() async throws {
        let box = try TestSandbox(), gate = FetchGate()
        try await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["qoder"]), automaticallyRefresh: false,
                                      desktopController: .init(authorize: { _ in await gate.wait(); return "available" }, fetch: { _ in .success(ViewTests.quota("qoder")) }))
            defer { model.stop() }
            model.authorizeDesktopKeychain(preferredID: "qoder")
            while await gate.requests == 0 { await Task.yield() }
            let view = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
            #expect(view.findAll(DesktopConnectionProgress.self).count == 1)
            try view.find(button: "移除").tap()
            let removed = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
            try removed.find(ViewType.Button.self, where: { try $0.accessibilityIdentifier() == "add-provider-qoder" }).tap()
            await gate.release()
            for _ in 0..<10 { await Task.yield() }
            #expect(model.prefs.isProviderEnabled("qoder"))
            #expect(model.items.count == 1)
            #expect(model.items.first?.isPending == true)
        }
    }

    @Test func oldRefreshCannotDropANewlyAddedPlaceholder() async throws {
        let box = try TestSandbox(), gate = FetchGate()
        await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["cursor"]), automaticallyRefresh: false,
                                      environment: .init(fetch: { _, _ in await gate.wait(); return .success(ViewTests.quota("cursor")) }))
            defer { model.stop() }
            let request = Task { await model.refresh(force: true) }
            while await gate.requests == 0 { await Task.yield() }
            model.removeItemFromPanel("cursor")
            model.addItemToPanel("glm")
            await gate.release()
            await request.value
            #expect(model.items.count == 1)
            #expect(model.items.first?.id == "glm")
            #expect(model.items.first?.isPending == true)
        }
    }

    @Test func existingCopilotTokenCanBeEditedAndBalanceExpiryIsVisible() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: ["copilot", "dsh"])
            prefs.setCredential("expired", for: "copilotToken", immediate: true)
            prefs.setCredential("expired", for: "deepseekWebToken", immediate: true)
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false, environment: .init(fetch: { _, _ in .authExpired("登录过期") }))
            defer { model.stop() }
            model.connectCopilotViaGHCLI()
            #expect(model.focusedProviderID == "copilot")
            await model.refresh(force: true)
            for id in ["copilot", "dsh"] {
                model.openSettings(focusing: id)
                let view = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
                #expect(view.findAll(ViewType.Text.self).contains { (try? $0.string()) == (id == "copilot" ? "凭据失效" : "登录过期") })
            }
        }
    }

    @Test func removingWebLoginInvalidatesVerificationBeforeSavingCredentials() async throws {
        let box = try TestSandbox(), gate = FetchGate()
        await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: ["chatgpt"])
            prefs.setCredential("saved-account", for: "chatgptWebToken", immediate: true)
            let h = WebLoginTests.Harness()
            var environment = h.environment
            environment.evaluate = { _, _ in await gate.wait(); return "old-request-token" }
            let login = WebLoginController(preferences: prefs, environment: environment)
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false,
                                      environment: .init(webLogin: { login.presentLogin(for: $0, switchAccount: $1, onState: $2, onSuccess: $3) }, cancelWebLogin: { login.cancelLogin(forProviderID: $0) }))
            defer { model.stop(); login.tearDownWebView(restorePreviousApp: false) }
            model.presentWebLogin(for: .chatgpt)
            let request = Task { await login.checkSessionIfOnTargetHost() }
            while await gate.requests == 0 { await Task.yield() }
            login.cancelLogin(forProviderID: "glm")
            #expect(login.statusText != nil)
            model.removeItemFromPanel("chatgpt")
            #expect(login.statusText == nil)
            await gate.release()
            await request.value
            #expect(prefs.credential(for: "chatgptWebToken") == "saved-account")
            #expect(model.items.isEmpty)
        }
    }

    @Test func removedGeminiSyncCannotOverwriteAReaddedSync() async throws {
        let box = try TestSandbox(), gate = FetchGate()
        try await box.run { _ in
            var reads = 0, oldReturned = false
            let sync = GeminiSyncController(isTrusted: { true }, read: {
                reads += 1
                if reads == 1 {
                    await gate.wait(); oldReturned = true
                    return try GeminiDesktopQuota.parse(["Current usage", "90% used", "Weekly limit", "90% used"], at: Date())
                }
                return try GeminiDesktopQuota.parse(["Current usage", "20% used", "Weekly limit", "10% used"], at: Date())
            })
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["gemini"]), automaticallyRefresh: false, geminiController: sync)
            defer { model.stop() }
            model.syncGemini()
            while await gate.requests == 0 { await Task.yield() }
            model.removeItemFromPanel("gemini")
            #expect(!model.readingGemini)
            model.addItemToPanel("gemini")
            model.syncGemini()
            try await ModelFlowTests.settle { !model.readingGemini }
            await gate.release()
            try await ModelFlowTests.settle { oldReturned }
            #expect(model.items.first?.remainingPercent == 80)
            #expect(model.geminiSyncHint == nil)
        }
    }

    @Test(arguments: [true, false])
    func cursorCookieRotationIsBoundToTheLoginSession(cancelled: Bool) async throws {
        let box = try TestSandbox(), delivery = DispatchSemaphore(value: 0)
        var reply = HTTPFixture.Reply.json(["isUnlimited": true])
        reply.headers = ["Set-Cookie": "WorkosCursorSessionToken=late-account; Path=/; Secure"]
        reply.deliveryGate = delivery
        try await box.run([reply]) { http in
            let prefs = ModelFlowTests.prefs(box, enabled: ["cursor"])
            prefs.setCredential("WorkosCursorSessionToken=saved-account", for: "cursorCookie", immediate: true)
            let h = WebLoginTests.Harness()
            h.cookies = [HTTPCookie(properties: [.name: "WorkosCursorSessionToken", .value: "new-login", .domain: "www.cursor.com", .path: "/"])!]
            let login = WebLoginController(preferences: prefs, environment: h.environment)
            defer { delivery.signal(); login.tearDownWebView(restorePreviousApp: false) }
            var completed = false
            login.presentLogin(for: .cursor) { _ in completed = true }
            try await PublicBalanceProviders.$saveRotatedCookie.withValue({ key, value in
                await MainActor.run { prefs.updateRotatedCookieSilently(secretKey: key, newHeader: value) }
            }) {
                let request = Task { await login.checkSessionIfOnTargetHost() }
                try await ModelFlowTests.settle { !http.requests.isEmpty }
                if cancelled { login.cancelLogin(forProviderID: "cursor") }
                delivery.signal()
                await request.value
            }
            #expect(completed == !cancelled)
            #expect(prefs.credential(for: "cursorCookie") == (cancelled ? "WorkosCursorSessionToken=saved-account" : "WorkosCursorSessionToken=late-account"))
        }
    }

    @Test func removedClaudeBackgroundProgressDoesNotBlockReconnect() async throws {
        let box = try TestSandbox(), gate = FetchGate()
        try await box.run { _ in
            box.defaults.set(true, forKey: ClaudeCLIService.connectedKey)
            var statusReads = 0
            let service = ClaudeCLIService(defaults: box.defaults, findBinary: { "fixture" }, probeDirectory: { box.home }, execute: { request in
                if request.terminal { return (0, ClaudeCLITests.usage) }
                statusReads += 1
                if statusReads == 1 { await gate.wait() }
                return (0, #"{"loggedIn":true,"authMethod":"claude.ai"}"#)
            })
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["claude"]), automaticallyRefresh: false, claudeService: service, environment: .init(findExecutable: { _ in "fixture" }))
            defer { model.stop() }
            let background = Task { await model.refresh(force: true) }
            for _ in 0..<200 {
                if await gate.requests > 0 { break }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            try #require(await gate.requests > 0)
            model.removeItemFromPanel("claude")
            #expect(model.claudeRefreshState == nil)
            model.addItemToPanel("claude")
            model.connectClaude()
            #expect(model.connectionState(for: "claude") != nil)
            await gate.release()
            await background.value
            try await ModelFlowTests.settle { model.connectionState(for: "claude")?.isBusy != true }
            #expect(model.claudeRefreshState == nil)
            #expect(statusReads == 2)
            #expect(model.items.first?.remainingPercent == 19)
        }
    }
}
