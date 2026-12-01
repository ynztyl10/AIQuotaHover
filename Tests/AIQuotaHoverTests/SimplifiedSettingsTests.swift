import SwiftUI
import Testing
import ViewInspector
@testable import AIQuotaHover

@MainActor @Suite(.serialized)
struct SimplifiedSettingsTests {
    @Test func failedGHConnectionExpandsTokenEditorInTheMountedSettingsView() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["copilot", "chatgpt"]), automaticallyRefresh: false,
                                      environment: .init(ghToken: { nil }))
            defer { model.stop() }
            let state = SettingsInteraction()
            let settings = InlineSettingsView(viewModel: model, scanProvider: { InteractionTests.installed }, interaction: state)
            let root = try settings.inspect().view(InlineSettingsView.self).vStack()
            model.connectCopilotViaGHCLI()
            try await ModelFlowTests.settle { model.focusedProviderID == "copilot" }
            try? root.callOnChange(oldValue: Optional<String>.none, newValue: Optional("copilot"))
            #expect(state.expandedKeyID == "copilot")
            #expect(try settings.inspect().findAll(ViewType.TextField.self).count == 1)
            model.openSettings(focusing: "chatgpt")
            try? root.callOnChange(oldValue: Optional("copilot"), newValue: Optional("chatgpt"))
            #expect(state.expandedKeyID == nil)
        }
    }

    @Test func dashboardRoutesSettingsAndBothCardKindsToTheirOwnConfiguration() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["glm", "dsh"]), automaticallyRefresh: false)
            defer { model.stop() }
            let panel = QuotaPanelView(viewModel: model, onTogglePin: {})
            let view = try panel.inspect()
            try view.find(ViewType.Button.self, where: { try $0.accessibilityIdentifier() == "open-global-settings" }).tap()
            #expect(model.isShowingSettings)
            #expect(model.focusedProviderID == nil)
            model.closeInlineSettings()
            let tile = try panel.inspect().find(QuotaBentoTile.self).actualView()
            let configureQuota = try #require(tile.onConfigure)
            configureQuota()
            #expect(model.focusedProviderID == "glm")
            #expect(try InlineSettingsView(viewModel: model).inspect().findAll(ViewType.TextField.self).count == 1)
            model.closeInlineSettings()
            let balance = try panel.inspect().find(BalanceWideBar.self).actualView()
            let configureBalance = try #require(balance.onConfigure)
            configureBalance()
            #expect(model.focusedProviderID == "dsh")
        }
    }

    @Test func networkFailureOffersRetryWithoutRequestingNewLogin() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            var logins = 0
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["chatgpt"]), automaticallyRefresh: false,
                                      environment: .init(fetch: { _, _ in .transientFailure("offline") }, webLogin: { _, _, _, _ in logins += 1 }))
            defer { model.stop() }
            await model.refresh(force: true)
            for page in ["add", "settings"] {
                model.settingsPage = page
                model.focusedProviderID = page == "settings" ? "chatgpt" : nil
                let view = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
                try view.find(button: "重试").tap()
                #expect(!view.findAll(ViewType.Text.self).contains { (try? $0.string()) == "待登录" })
            }
            #expect(logins == 0)
        }
    }

    @Test func settingsContainsGlobalPreferencesWithoutAnApplicationList() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["glm", "chatgpt"]), automaticallyRefresh: false)
            defer { model.stop() }
            model.openSettings()
            let view = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
            let texts = view.findAll(ViewType.Text.self).compactMap { try? $0.string() }
            #expect(view.findAll(ViewType.Toggle.self).count == 2)
            #expect(view.findAll(ViewType.Picker.self).count == 1)
            #expect(view.findAll(BrandBadge.self).isEmpty)
            #expect(!texts.contains { $0.contains("已添加") || $0.contains("一键添加") })
            #expect(!texts.contains("移除"))
        }
    }

    @Test func providerConfigurationShowsOnlySelectedAccountAndNeverWebTokens() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ["glm", "chatgpt"]), automaticallyRefresh: false)
            defer { model.stop() }
            for id in ["glm", "chatgpt"] {
                model.openSettings(focusing: id)
                let view = try InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }).inspect()
                #expect(view.findAll(BrandBadge.self).count == 1)
                #expect(view.findAll(ViewType.Toggle.self).isEmpty)
                #expect(view.findAll(ViewType.TextField.self).count == (id == "glm" ? 1 : 0))
            }
        }
    }
}
