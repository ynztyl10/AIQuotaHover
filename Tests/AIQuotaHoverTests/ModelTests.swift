import Foundation
import Testing
@testable import AIQuotaHover
@testable import QuotaAdapters

@MainActor
struct ModelTests {
    @Test func quotaPresentationHandlesBoundsStatusesAndCountdowns() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for (seconds, text) in [(0.0, "即将刷新"), (60, "1分钟后刷新"), (3660, "1小时01分后刷新"), (86400, "1天后刷新"), (90000, "1天1小时后刷新")] {
            let item = QuotaItem(id: "a", name: "A", kind: "quota", windowLabel: nil, remainingPercent: 60, remainingText: "60%", subText: nil, resetsAt: now.addingTimeInterval(seconds), status: "ok")
            #expect(item.countdownString(from: now) == text)
        }
        for action in ["connect_claude", "setup_agy", "sync_gemini", "login_claude", "connect_copilot", "auth_desktop", "open_app", "open_settings", "retry", "unknown"] {
            var item = ViewTests.quota()
            item.actionKind = action
            #expect(!item.actionSymbolName.isEmpty)
            #expect((item.actionButtonTitle == nil) == (action == "unknown"))
            #expect(item.clampedFraction == 0.42)
            _ = item.accentColor
            item.isStale = true
            #expect(item.countdownString(from: now).contains("缓存"))
        }
        for status in ["pending", "critical", "warning", "ok"] {
            let item = ViewTests.quota(status: status)
            _ = item.accentColor
            #expect(item.clampedFraction == (status == "pending" ? 0 : 0.42))
        }
    }

    @Test func preferencesPersistOnlyInTheirSandboxAndNormalizeOrder() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let prefs = AppPreferences(defaults: box.defaults)
            var changes = 0, orders = 0
            prefs.onChange = { changes += 1 }; prefs.onOrderChange = { orders += 1 }
            prefs.showPercentInMenuBar = false
            prefs.refreshIntervalSeconds = 30
            prefs.launchAtLogin = true
            #expect(FileManager.default.fileExists(atPath: box.home.appendingPathComponent("Library/LaunchAgents/com.local.ai-quota-hover.plist").path))
            prefs.launchAtLogin = false
            prefs.setProviderEnabled("unknown", true)
            prefs.setProviderEnabled("claude", true)
            #expect(prefs.isProviderEnabled("claude"))
            prefs.setProviderEnabled("claude", false)
            #expect(!prefs.isProviderEnabled("claude"))
            prefs.setCredential(" fixture \n", for: "fixture", immediate: true)
            prefs.setCredential("fixture", for: "fixture", immediate: true)
            #expect(prefs.credential(for: "fixture") == "fixture")
            #expect(prefs.credential(for: nil).isEmpty)
            let before = changes
            prefs.updateRotatedCookieSilently(secretKey: "fixture", newHeader: "a=b")
            prefs.updateRotatedCookieSilently(secretKey: "fixture", newHeader: "a=b")
            prefs.updateRotatedCookieSilently(secretKey: "fixture", newHeader: "")
            #expect(changes == before)
            prefs.providerOrder = ["claude", "claude", "unknown"]
            #expect(prefs.normalizedProviderOrder.first == "claude")
            #expect(Set(prefs.normalizedProviderOrder).count == ProviderCatalog.all.count)
            prefs.moveProvider(fromID: "claude", toID: "cursor")
            prefs.moveProvider(fromID: "claude", toID: "claude")
            prefs.moveProvider(fromID: "missing", toID: "claude")
            #expect(orders == 2)
            let reread = AppPreferences(defaults: box.defaults)
            #expect(reread.credential(for: "fixture") == "a=b")
            #expect(!reread.showPercentInMenuBar)
            prefs.setCredential("debounced", for: "fixture")
            try await Task.sleep(nanoseconds: 450_000_000)
            #expect(changes > before)
        }
    }

    @Test func cookieInputsAndNumericHelpersRejectMalformedValues() {
        for input in ["a=b", "Cookie: a=b\r\n", "curl https://example.test -H 'Cookie: a=b'", "curl https://example.test --cookie 'a=b'", "curl https://example.test -b $'a=b'"] {
            #expect(AppPreferences.normalizedCookieHeader(from: input) == "a=b")
        }
        for input in ["", "raw", "curl https://example.test -H 'Cookie: invalid'"] { #expect(AppPreferences.normalizedCookieHeader(from: input) == nil) }
        #expect(HoverDataFetcher.doubleVal(" 42.5 ") == 42.5)
        #expect(HoverDataFetcher.doubleVal(Double.infinity) == nil)
        #expect(HoverDataFetcher.safeInt("3.6") == 4)
        #expect(HoverDataFetcher.safeInt(1e30) == nil)
        for input: Any in [1_800_000_000, 1_800_000_000_000, "2030-01-01T00:00:00Z", "2030-01-01T00:00:00.000Z"] { #expect(HoverDataFetcher.parseDate(input) != nil) }
        #expect(HoverDataFetcher.parseDate("invalid") == nil)
        for value in [0.0, 20, 60] { #expect(["critical", "warning", "ok"].contains(HoverDataFetcher.statusFor(value))) }
        for minutes: Int? in [nil, 0, 60, 300, 1440, 10080, 43200, 99999] { #expect(!HoverDataFetcher.windowTag(minutes: minutes).isEmpty) }
    }

    @Test func catalogAndBalancePoliciesCoverEveryAuthStyle() {
        for desc in ProviderCatalog.all {
            _ = desc.needsManualKeyOnAdd; _ = desc.keyPlaceholder; _ = desc.keyPortalURL; _ = desc.webLoginProvider
            for result: FetchOutcome? in [nil, .unconfigured("fixture"), .authExpired("fixture"), .needsKeychainAuth("fixture"), .transientFailure("fixture"), .success(ViewTests.quota())] {
                _ = QuotaViewModel.defaultActionKind(for: desc, outcome: result)
            }
        }
        for currency in ["CNY", "USD", "EUR"] {
            for amount in [-1.0, 0, 5, 20, 100, Double.infinity] {
                let item = BalancePolicy.makeBalanceItem(id: "fixture", name: "Fixture", amount: amount, currency: currency, subtitle: "")
                #expect(item.remainingPercent.isFinite)
                #expect(!item.remainingText.isEmpty)
            }
        }
        for state in [DesktopConnectionState.checkingLogin, .browserLogin, .authorizing, .loading, .failed("fixture")] {
            #expect(!state.title.isEmpty); #expect(!state.detail.isEmpty)
        }
    }

    @Test func viewModelNavigationManualResultsAndCache() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let prefs = AppPreferences(defaults: box.defaults)
            for id in ProviderCatalog.defaultOrder { prefs.setProviderEnabled(id, false) }
            prefs.setProviderEnabled("claude", true)
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false)
            defer { model.stop() }
            model.openInlineSettings(); #expect(model.isShowingSettings)
            model.openSettings(focusing: "claude"); #expect(model.settingsPage == "settings")
            model.closeInlineSettings(); #expect(!model.isShowingSettings)
            model.openAddAgentCatalog(); #expect(model.settingsPage == "add")
            model.applyInteractiveLoginResult(ViewTests.quota(), refreshOthers: false)
            prefs.setProviderEnabled("gemini", true)
            model.applyInteractiveLoginResult(ViewTests.quota("gemini"), refreshOthers: false)
            #expect(model.gridItems.count == 2)
            #expect(model.balanceItems.isEmpty)
            #expect(model.mostUrgentItem != nil)
            #expect(model.relativeUpdateText() == "刚刚更新")
            model.moveItem(fromID: "claude", toID: "gemini")
            model.reorderItemsInPlace()
            let restored = QuotaViewModel(prefs: prefs, automaticallyRefresh: false)
            #expect(restored.items.contains { $0.id == "claude" && !$0.isPending })
            model.setPanelVisible(true); model.setPanelVisible(false)
            model.removeItemFromPanel("claude")
            #expect(!prefs.isProviderEnabled("claude"))
            for age in [30.0, 3600, 86400] { model.lastUpdated = Date().addingTimeInterval(-age); #expect(!model.relativeUpdateText().isEmpty) }
        }
    }
}
