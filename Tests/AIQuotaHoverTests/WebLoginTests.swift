import AppKit
import WebKit
import Testing
@testable import AIQuotaHover

@MainActor @Suite(.serialized)
struct WebLoginTests {
    final class OfflineWebView: WKWebView {
        var location: URL?
        var loaded: [URL] = []
        override var url: URL? { location }
        override func load(_ request: URLRequest) -> WKNavigation? {
            location = request.url
            if let location { loaded.append(location) }
            return nil
        }
    }
    @MainActor final class Harness {
        init() { _ = NSApplication.shared }
        var web: OfflineWebView!
        var cookies: [HTTPCookie] = []
        var token = "fixture-token"
        var clipboard: String?
        var opened: [URL] = []
        var scripts: [String] = []
        var poll: Timer?
        var environment: WebLoginController.Environment {
            .init(makeWebView: { [self] config in
                config.websiteDataStore = .nonPersistent()
                web = OfflineWebView(frame: .zero, configuration: config)
                return web
            }, present: { _ in }, clipboard: { [self] in clipboard }, schedulePoll: { [self] in poll = $0 }, openURL: { [self] in opened.append($0) }, cookies: { [self] _ in cookies }, evaluate: { [self] _, script in scripts.append(script); return token })
        }
    }
    static let providers: [WebLoginProvider] = [.claude, .chatgpt, .cursor, .deepseek, .workbuddy]
    static func replies(_ provider: WebLoginProvider) -> [HTTPFixture.Reply] {
        switch provider {
        case .claude: return [.json([["uuid": "test"]]), .json(["five_hour": ["utilization": 20]])]
        case .chatgpt: return [.json(["rate_limit": ["limit_reached": false]])]
        case .cursor: return [.json(["isUnlimited": true])]
        case .deepseek: return [.json(["data": ["biz_data": ["normal_wallets": [["currency": "CNY", "balance": 20]]]]])]
        case .workbuddy: return [.json(["totalCredits": 100, "remainingCredits": 50])]
        }
    }

    @Test func successfulLoginSavesVerifiedCredentialAndCompletesOnce() async throws {
        let box = try TestSandbox()
        for provider in Self.providers {
            try await box.run(Self.replies(provider)) { http in
                let h = Harness(), prefs = AppPreferences(defaults: box.defaults)
                let controller = WebLoginController(preferences: prefs, environment: h.environment)
                var results: [QuotaItem] = []
                controller.presentLogin(for: provider) { results.append($0) }
                defer { controller.tearDownWebView(restorePreviousApp: false) }
                #expect(!controller.isWindowVisible)
                #expect(controller.statusText?.contains(provider.displayName) == true)
                #expect(h.web.loaded == [provider.startURL])
                #expect(!provider.clearDomainMatchers.isEmpty)
                let domain = provider.startURL.host!
                let name = provider == .claude ? "sessionKey" : "WorkosCursorSessionToken"
                h.cookies = [HTTPCookie(properties: [.name: name, .value: "fixture", .domain: domain, .path: "/"])!]
                await controller.checkSessionIfOnTargetHost()
                #expect(results.count == 1)
                #expect(!prefs.credential(for: provider.secretStorageKey).isEmpty)
                #expect(controller.statusText?.contains("绑定成功") == true)
                let count = http.requests.count
                await controller.checkSessionIfOnTargetHost()
                #expect(http.requests.count == count)
                #expect(results.count == 1)
            }
        }
    }

    @Test func missingInvalidAndUnrelatedLoginStateDoesNotSave() async throws {
        let box = try TestSandbox()
        for provider in Self.providers {
            await box.run(Array(repeating: .init(status: 401), count: 6)) { _ in
                let h = Harness(), prefs = AppPreferences(defaults: box.defaults)
                let controller = WebLoginController(preferences: prefs, environment: h.environment)
                controller.presentLogin(for: provider) { _ in Issue.record("Unexpected login success") }
                defer { controller.tearDownWebView(restorePreviousApp: false) }
                h.web.location = URL(string: "https://evil" + provider.startURL.host!.replacingOccurrences(of: "www.", with: "") + "/")
                await controller.checkSessionIfOnTargetHost()
                #expect(h.scripts.isEmpty)
                h.web.location = provider.startURL
                h.token = ""
                await controller.checkSessionIfOnTargetHost()
                h.token = "fixture"
                h.cookies = [HTTPCookie(properties: [.name: provider == .claude ? "sessionKey" : "WorkosCursorSessionToken", .value: "fixture", .domain: provider.startURL.host!, .path: "/"])!]
                await controller.checkSessionIfOnTargetHost()
                #expect(prefs.credential(for: provider.secretStorageKey).isEmpty)
                h.web.location = URL(string: provider.startURL.absoluteString + "/login")
                await controller.checkSessionIfOnTargetHost()
                controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
                await controller.checkSessionIfOnTargetHost()
                #expect(controller.statusText == nil)
            }
        }
        #expect(!WebLoginController.matchesDomain("evilcursor.com", "cursor.com"))
        #expect(WebLoginController.matchesDomain(".cursor.com", "cursor.com"))
    }

    @Test func clipboardImportShowsProgressAndValidatesBeforeSaving() async throws {
        let box = try TestSandbox()
        for provider in [WebLoginProvider.claude, .cursor, .workbuddy] {
            try await box.run(Self.replies(provider)) { _ in
                let h = Harness(), prefs = AppPreferences(defaults: box.defaults)
                let controller = WebLoginController(preferences: prefs, environment: h.environment)
                var completed = false
                controller.presentLogin(for: provider) { _ in completed = true }
                defer { controller.tearDownWebView(restorePreviousApp: false) }
                controller.handleClipboardFallback()
                #expect(h.opened == [provider.startURL])
                h.clipboard = provider == .cursor ? "fixture-session-token" : "sessionKey=fixture"
                controller.handleClipboardFallback()
                #expect(controller.statusText == "正在验证剪贴板凭证…")
                for _ in 0..<100 where !completed { try await Task.sleep(nanoseconds: 10_000_000) }
                #expect(completed)
                #expect(!prefs.credential(for: provider.secretStorageKey).isEmpty)
            }
        }
        await box.run([.init(status: 401)]) { _ in
            let h = Harness(), prefs = AppPreferences(defaults: box.defaults)
            let controller = WebLoginController(preferences: prefs, environment: h.environment)
            controller.presentLogin(for: .cursor) { _ in Issue.record("Invalid credential accepted") }
            h.clipboard = "session=expired"
            controller.handleClipboardFallback()
            for _ in 0..<50 where controller.statusText == "正在验证剪贴板凭证…" { try? await Task.sleep(nanoseconds: 10_000_000) }
            #expect(controller.statusText?.contains("过期") == true)
            controller.tearDownWebView(restorePreviousApp: false)
        }
    }

    @Test func clearAccountReloadAndStaleVerificationCannotComplete() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let h = Harness(), prefs = AppPreferences(defaults: box.defaults)
            let controller = WebLoginController(preferences: prefs, environment: h.environment)
            controller.handleClearAndReload()
            controller.handleClipboardFallback()
            controller.presentLogin(for: .cursor) { _ in Issue.record("Unexpected callback") }
            controller.handleClearAndReload()
            #expect(controller.statusText?.contains("正在清除") == true)
            for _ in 0..<100 where h.web.loaded.count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
            #expect(h.web.loaded.count == 2)
            controller.tearDownWebView(restorePreviousApp: false)
        }
    }
}
