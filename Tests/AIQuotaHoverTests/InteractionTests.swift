import AppKit
import SwiftUI
import Testing
import ViewInspector
@testable import AIQuotaHover

@MainActor @Suite(.serialized)
struct InteractionTests {
    static let installed = LocalAppScanResult(installedIDs: Set(ProviderCatalog.defaultOrder), hasCodexAuth: true, hasClaudeCodeCreds: true, hasCopilotToken: true, hasGHCLI: true, hasDSHDesktopApp: true)
    func model(_ box: TestSandbox, ids: [String] = []) -> QuotaViewModel {
        QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: ids), automaticallyRefresh: false,
            desktopController: .init(authorize: { _ in "cancelled" }, fetch: { _ in .unconfigured("fixture") }),
            geminiController: GeminiSyncController(isTrusted: { true }, requestPermission: {}, read: { throw CancellationError() }),
            environment: .init(openURL: { _ in }, findExecutable: { _ in nil }, fetch: { _, _ in .unconfigured("fixture") }, ghToken: { nil }, webLogin: { _, _, _, _ in }, openClient: { _ in true }))
    }

    @Test func addingAndConfiguringEveryProviderDispatchesSafely() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            for desc in ProviderCatalog.all {
                let model = model(box)
                defer { model.stop() }
                let state = SettingsInteraction()
                model.settingsPage = "add"
                let settings = InlineSettingsView(viewModel: model, scanProvider: { Self.installed }, interaction: state, clipboard: { "fixture-key" })
                let view = try settings.inspect()
                let add = try #require(view.findAll(ViewType.Button.self).first { (try? $0.accessibilityIdentifier()) == "add-provider-\(desc.id)" })
                try add.tap()
                #expect(model.prefs.isProviderEnabled(desc.id))
                if desc.needsManualKeyOnAdd { #expect(state.expandedKeyID == desc.id) }
                model.openSettings(focusing: desc.id)
                state.expandedKeyID = nil
                let managed = try settings.inspect()
                for button in managed.findAll(ViewType.Button.self) {
                    let title = (try? button.labelView().find(ViewType.Text.self).string()) ?? ""
                    if ["连接", "同步", "授权", "登录", "接入说明", "Token", "Key"].contains(title) { try button.tap() }
                }
                try await Task.sleep(nanoseconds: 5_000_000)
                if desc.keyPlaceholder != nil, let key = desc.primarySecretKey {
                    state.expandedKeyID = desc.id
                    let editing = try settings.inspect()
                    let field = try editing.find(ViewType.TextField.self)
                    try field.setInput("fixture-value")
                    #expect(model.prefs.credential(for: key) == "fixture-value")
                    try field.simultaneousGesture(TapGesture.self).callOnEnded(value: ())
                    if let get = try? editing.find(button: "获取") { try get.tap() }
                    try editing.find(button: "粘贴").tap()
                    #expect(model.prefs.credential(for: key) == "fixture-key")
                    #expect(state.expandedKeyID == nil)
                    state.expandedKeyID = desc.id
                    try settings.inspect().find(button: "保存").tap()
                    #expect(state.expandedKeyID == nil)
                }
                model.items = [ViewTests.quota(desc.id)]
                model.openSettings(focusing: desc.id)
                let loaded = try settings.inspect()
                #expect(!loaded.findAll(ViewType.Text.self).isEmpty)
                try loaded.find(button: "移除").tap()
                #expect(!model.prefs.isProviderEnabled(desc.id))
                #expect(model.items.isEmpty)
            }
        }
    }

    @Test func independentSettingsAndFocusedKeyEditorPreservePreferencesAndFocus() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let model = model(box, ids: ["glm", "kimi"])
            defer { model.stop() }
            let state = SettingsInteraction()
            model.openSettings()
            let settings = InlineSettingsView(viewModel: model, scanProvider: { ViewTests.scan }, interaction: state, clipboard: { nil })
            let toggles = try settings.inspect().findAll(ViewType.Toggle.self)
            #expect(toggles.count == 2)
            for toggle in toggles where try toggle.isOn() { try toggle.tap() }
            try settings.inspect().find(ViewType.Picker.self).select(value: 120)
            #expect(model.prefs.refreshIntervalSeconds == 120)
            model.openSettings(focusing: "glm")
            let root = try settings.inspect().view(InlineSettingsView.self).vStack()
            try root.callOnAppear()
            #expect(state.expandedKeyID == "glm")
            try settings.inspect().find(button: "粘贴").tap()
            #expect(state.expandedKeyID == "glm")
            #expect(try settings.inspect().findAll(ViewType.Toggle.self).isEmpty)
            var releases = 0
            model.onReleaseKeyFocus = { releases += 1 }
            try root.callOnDisappear()
            #expect(releases == 1)
        }
    }

    @Test func dashboardDragReordersAndRemovesOnlyOutsideBoundary() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let model = model(box, ids: ["glm", "kimi", "dsh"])
            defer { model.stop() }
            model.items = [ViewTests.quota("glm"), ViewTests.quota("kimi"), BalancePolicy.makeBalanceItem(id: "dsh", name: "DSH", amount: 10, currency: "CNY", subtitle: "fixture")]
            let state = DashboardInteraction()
            state.cardFrames = ["glm": CGRect(x: 0, y: 0, width: 140, height: 100), "kimi": CGRect(x: 150, y: 0, width: 140, height: 100), "dsh": CGRect(x: 0, y: 110, width: 290, height: 50)]
            state.cardsContainerSize = CGSize(width: 300, height: 180)
            var pins = 0
            let panel = QuotaPanelView(viewModel: model, onTogglePin: { pins += 1 }, interaction: state)
            let inspected = try panel.inspect()
            let card = try inspected.findAll(QuotaBentoTile.self).first!
            let drag = try card.simultaneousGesture(DragGesture.self)
            let move = DragGesture.Value(time: Date(), location: CGPoint(x: 220, y: 50), startLocation: CGPoint(x: 50, y: 50), velocity: .zero)
            try drag.callOnChanged(value: move)
            #expect(state.draggingItem?.id == "glm")
            #expect(!state.isHoveringRemoveZone)
            #expect(model.prefs.normalizedProviderOrder.firstIndex(of: "kimi")! < model.prefs.normalizedProviderOrder.firstIndex(of: "glm")!)
            let active = try panel.inspect()
            #expect(active.findAll(QuotaBentoTile.self).count >= 2)
            let outside = DragGesture.Value(time: Date(), location: CGPoint(x: -30, y: 50), startLocation: CGPoint(x: 50, y: 50), velocity: .zero)
            try drag.callOnChanged(value: outside)
            #expect(state.isHoveringRemoveZone)
            _ = try panel.inspect().findAll(ViewType.Text.self)
            try drag.callOnEnded(value: outside)
            #expect(!model.prefs.isProviderEnabled("glm"))
            #expect(state.draggingItem == nil)
            let balance = try panel.inspect().find(BalanceWideBar.self)
            let balanceDrag = try balance.simultaneousGesture(DragGesture.self)
            let balanceMove = DragGesture.Value(time: Date(), location: CGPoint(x: 50, y: 130), startLocation: CGPoint(x: 30, y: 120), velocity: .zero)
            try balanceDrag.callOnChanged(value: balanceMove)
            #expect(state.draggingItem?.kind == "balance")
            _ = try panel.inspect().findAll(BalanceWideBar.self)
            try balanceDrag.callOnEnded(value: balanceMove)
            #expect(model.prefs.isProviderEnabled("dsh"))
            var frames = CardFramePreferenceKey.defaultValue
            CardFramePreferenceKey.reduce(value: &frames) { ["dsh": .zero] }
            CardFramePreferenceKey.reduce(value: &frames) { ["dsh": CGRect(x: 1, y: 2, width: 3, height: 4)] }
            #expect(frames["dsh"]?.height == 4)
        }
    }

    @Test func syncedGeminiAndHoverRemovalRenderCorrectState() throws {
        for age in [0.0, 86400.0] {
            for syncing in [true, false] {
                var item = ViewTests.quota("gemini", status: "critical")
                item.geminiSyncedAt = Date().addingTimeInterval(-age)
                var removes = 0
                let tile = QuotaBentoTile(item: item, now: Date(), onAction: {}, onRemove: { removes += 1 }, isSyncingGemini: syncing, isHovering: true)
                let view = try tile.inspect()
                let strings = view.findAll(ViewType.Text.self).compactMap { try? $0.string() }
                #expect(strings.contains { syncing ? $0 == "正在同步…" : $0.contains("已同步") })
                for button in view.findAll(ViewType.Button.self) where !button.isDisabled() { try button.tap() }
                #expect(removes == 1)
                let idleTile = QuotaBentoTile(item: item, now: Date(), onAction: {}, onRemove: { removes += 1 }, isSyncingGemini: syncing, isHovering: false)
                for button in try idleTile.inspect().findAll(ViewType.Button.self) where !button.isDisabled() { try button.tap() }
                #expect(removes == 1)
            }
        }
        var removed = 0
        let balance = BalanceWideBar(item: ViewTests.quota("dsh"), onAction: {}, onRemove: { removed += 1 }, isHovering: true)
        let contents = try balance.inspect()
        for button in contents.findAll(ViewType.Button.self) { try button.tap() }
        #expect(removed == 1)
    }
}
