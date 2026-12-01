import AppKit
import SwiftUI
import Testing
import ViewInspector
@testable import AIQuotaHover

@MainActor @Suite(.serialized)
struct ViewTests {
    static let scan = LocalAppScanResult(installedIDs: [], hasCodexAuth: false, hasClaudeCodeCreds: false, hasCopilotToken: false, hasGHCLI: false, hasDSHDesktopApp: false)
    nonisolated static func quota(_ id: String = "claude", status: String = "ok", pending: Bool = false) -> QuotaItem {
        QuotaItem(id: id, name: id, kind: "quota", windowLabel: "5h", remainingPercent: pending ? -1 : 42,
                  remainingText: pending ? "--" : "42%", subText: "周 61%", resetsAt: nil, status: pending ? "pending" : status,
                  actionKind: id == "gemini" ? "sync_gemini" : "connect_claude", quotaDetails: "Fixture quota")
    }

    @Test func cardsRenderStatesAndDispatchActions() throws {
        for id in ProviderCatalog.defaultOrder + ["unknown"] {
            for pending in [true, false] {
                for phase: DesktopConnectionState? in [nil, .checkingLogin, .browserLogin, .authorizing, .loading, .failed("fixture") ] {
                    var actions = 0, cancels = 0
                    let item = Self.quota(id, pending: pending)
                    let card = QuotaBentoTile(item: item, now: Date(), onAction: { actions += 1 }, onRemove: {},
                                              geminiSyncHint: "fixture", isSyncingGemini: false, desktopConnectionState: phase, onCancel: { cancels += 1 })
                    let inspected = try card.inspect()
                    let texts = inspected.findAll(ViewType.Text.self).compactMap { try? $0.string() }
                    #expect(texts.contains(id))
                    if !pending { #expect(texts.contains("42%")) }
                    for button in inspected.findAll(ViewType.Button.self) {
                        if (try? button.isDisabled()) == false { try button.tap() }
                    }
                    if phase?.isBusy == true { #expect(cancels > 0) }
                    if pending, phase == nil { #expect(actions > 0) }
                }
            }
            let badge = try BrandBadge(id: id).inspect()
            #expect(!badge.findAll(ViewType.Image.self).isEmpty)
        }
    }

    @Test func balanceRowsRenderPendingAndLoaded() throws {
        for pending in [true, false] {
            var item = Self.quota("dsh", pending: pending)
            item.actionKind = "open_settings"
            var calls = 0
            let row = BalanceWideBar(item: item, onAction: { calls += 1 }, onRemove: {})
            let contents = try row.inspect()
            #expect(contents.findAll(ViewType.Text.self).contains { (try? $0.string()) == "dsh" })
            for button in contents.findAll(ViewType.Button.self) { try button.tap() }
            if pending { #expect(calls > 0) }
        }
    }

    @Test func dashboardAndSettingsBranchesUseTheInjectedPreferences() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let prefs = AppPreferences(defaults: box.defaults)
            for id in ProviderCatalog.defaultOrder { prefs.setProviderEnabled(id, false) }
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false)
            defer { model.stop() }
            let empty = try QuotaPanelView(viewModel: model, onTogglePin: {}).inspect()
            #expect(!empty.findAll(ViewType.Text.self).isEmpty)
            model.items = [Self.quota(), Self.quota("gemini")]
            let panel = try QuotaPanelView(viewModel: model, onTogglePin: {}).inspect()
            #expect(panel.findAll(QuotaBentoTile.self).count == 2)
            for id in ProviderCatalog.defaultOrder { prefs.setProviderEnabled(id, true) }
            for page in ["add", "settings"] {
                model.settingsPage = page
                let settings = InlineSettingsView(viewModel: model, scanProvider: { Self.scan })
                let inspected = try settings.inspect()
                #expect(!inspected.findAll(ViewType.Text.self).isEmpty)
                try inspected.find(button: "完成").tap()
                #expect(!model.isShowingSettings)
            }
        }
    }
}
