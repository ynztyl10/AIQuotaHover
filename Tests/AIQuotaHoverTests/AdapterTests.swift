import Foundation
import Testing
@testable import AIQuotaHover
@testable import QuotaAdapters

struct AdapterTests {
    static let qoder = "Library/Application Support/Qoder/auth.v1.dat.json"
    static let qwen = "Library/Application Support/QwenWorkCN/auth-v2.dat.json"

    @Test func qoderCredentialStatesAndQuotaVariants() async throws {
        let box = try TestSandbox()
        await box.run { _ in
            #expect(QoderAdapter.checkStatus().state == "missing")
            #expect(outcomeKind(await HoverDataFetcher.fetchQoder()) == "unconfigured")
        }
        for auth: [String: Any] in [[:], ["token": ""], ["access_token": "fixture", "user": ["id": 42]], ["accessToken": "fixture", "authenticationContext": "qoder.cn", "user": ["name": "Test"]]] {
            try box.json(Self.qoder, auth)
            await box.run(Array(repeating: .init(status: 401), count: 2)) { _ in
                let valid = auth["access_token"] != nil || auth["accessToken"] != nil
                #expect(QoderAdapter.checkStatus().state == (valid ? "available" : "invalid"))
                #expect(outcomeKind(await HoverDataFetcher.fetchQoder()) == (valid ? "expired" : "failure"))
            }
        }
        try box.json(Self.qoder, ["token": "fixture", "user": ["email": "fixture@example.test"]])
        let buckets: [[String: Any]] = [["total": 100, "used": 25], ["quota": 100, "remaining": 20], ["limit": 100, "available": 99.9], ["cap": 10, "consumed": 11], ["total": 100, "left": 10, "expiresAt": "2030-01-01"]]
        for bucket in buckets {
            for key in ["userQuota", "addOnQuota", "orgResourcePackage", "dedicatedResourcePackages"] {
                let value: Any = key == "dedicatedResourcePackages" ? [["available": false], bucket] : bucket
                try await box.run([.json(["data": ["enterpriseUsage": [key: value, "nextResetAt": 1_800_000_000]]])]) { http in
                    let item = try await QoderAdapter.fetchSnapshot()
                    #expect((0...100).contains(item.remainingPercent))
                    #expect(http.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
                    #expect(item.subText?.hasPrefix("余 ") == true)
                }
            }
        }
        for exceeded in [false, true] {
            try await box.run([.json(["qoderUsage": ["isQuotaExceeded": exceeded], "planName": "Pro"])]) { _ in
                let item = try await QoderAdapter.fetchSnapshot()
                #expect(item.remainingPercent == (exceeded ? 0 : 100))
            }
        }
        for reply in [HTTPFixture.Reply.json(["userQuota": ["total": 100]]), .json([:]), .init(status: 500), .init(error: URLError(.timedOut))] {
            await box.run([reply]) { _ in #expect(outcomeKind(await HoverDataFetcher.fetchQoder()) == "failure") }
        }
    }

    @Test func qwenContextsWalletFallbacksAndErrors() async throws {
        let box = try TestSandbox()
        await box.run { _ in
            #expect(QwenWorkAdapter.checkStatus().state == "missing")
            #expect(outcomeKind(await HoverDataFetcher.fetchQwenWork()) == "unconfigured")
        }
        try box.json(Self.qwen, [:])
        await box.run { _ in
            #expect(QwenWorkAdapter.checkStatus().state == "invalid")
            #expect(outcomeKind(await HoverDataFetcher.fetchQwenWork()) == "failure")
        }
        try box.json(Self.qwen, ["accessToken": "fixture", "user": ["nickname": "Test", "is_biz": true], "endpoints": ["apiOrigin": "https://fixture.test"]])
        let variants: [[String: Any]] = [["total": 100, "used": 25], ["cap": 100, "remaining": 10], ["limit": 100, "percentage": 0.3, "balance": 70], ["totalBalance": 150, "percentage": 40], ["total": 100, "used": 0, "expires_at": "2030-01-01"]]
        for bucket in variants {
            for key in ["user_quota", "dailyQuota", "monthly_quota", "addOnQuota", "orgResourcePackage"] {
                try await box.run([.json(["result": ["userQuota": [key: bucket]]]), .init(status: 404), .json(["nextUsedResetAt": "2030-01-01T00:00:00Z"])]) { http in
                    #expect(QwenWorkAdapter.checkStatus().account == "Test")
                    let item = try await QwenWorkAdapter.fetchSnapshot()
                    #expect((0...100).contains(item.remainingPercent))
                    #expect(item.resetsAt != nil)
                    #expect(http.requests.first?.url?.host == "fixture.test")
                    #expect(http.requests.count == 3)
                }
            }
        }
        try box.json(Self.qwen, ["token": "fixture", "user": ["email": "fixture@example.test"]])
        try await box.run([.json(["quota": ["total": 100, "percentage": 0.25]])]) { _ in
            let item = try await QwenWorkAdapter.fetchSnapshot()
            #expect(item.remainingPercent == 75)
            #expect(item.subText == "余 75")
        }
        for balance in [0, 5, 150] {
            try await box.run(Array(repeating: .json([:]), count: 4) + [.init(status: 404), .json(["balance": balance]), .init(status: 404), .json([:])]) { _ in
                let item = try await QwenWorkAdapter.fetchSnapshot()
                #expect(item.remainingText == String(balance))
                #expect(item.status == (balance == 0 ? "critical" : balance < 100 ? "warning" : "ok"))
            }
        }
        try await box.run(Array(repeating: .init(status: 404), count: 6) + [.json(["daily_credits": ["balance": 30], "monthly_credits": ["totalBalance": 40], "longterm_credits": ["total_balance": 50]])]) { _ in
            let item = try await QwenWorkAdapter.fetchSnapshot()
            #expect(item.remainingText == "120")
        }
        for reply in [HTTPFixture.Reply(status: 401), .init(status: 500), .json([:]), .json(["quota": ["total": 100]])] {
            await box.run(Array(repeating: reply, count: 8)) { _ in
                #expect(outcomeKind(await HoverDataFetcher.fetchQwenWork()) == (reply.status == 401 ? "expired" : "failure"))
            }
        }
    }

    @Test func dshParsesOnlyScopedCredentialsAndWallets() async throws {
        let box = try TestSandbox()
        try box.write(".dsh/.env", "# ignored\nBAD\nEMPTY=\n=empty\nDEEPSEEK_API_KEY='sk-fixture'\n")
        try box.write(".dsh/.credentials.yaml", """
        # fixture
        refs:
          'other': 'value'
        records:
          deepseek/account:
            token: 'fixture-oauth'
          other/account:
            accessToken: token2
            origin: https://fixture.test/
          secret/deepseek:
            secret: sk-second
          unscoped:
            token: ignored
        ignored:
          key: value
        """)
        try box.json(".dsh/dsh-api-dashboard.json", ["safeThreshold": 100, "warnThreshold": 20])
        for currency in ["CNY", "USD"] {
            for balance in [0, 1, 15, 150] {
                let wallet = HTTPFixture.Reply.json(["data": ["biz_data": ["normal_wallets": [["currency": currency, "balance": balance], [:]], "bonus_wallets": [["currency": "EUR", "balance": 7]]]]])
                try await box.run([wallet, .init(status: 500)]) { http in
                    #expect(DSHAdapter.loadCredentials().grants.count == 2)
                    #expect(DSHAdapter.loadCredentials().refs["OTHER"] == nil)
                    let item = try await DSHAdapter.fetchSnapshot()
                    #expect(item.isBalance)
                    #expect(item.remainingText == (currency == "CNY" ? "¥" : "$") + String(format: "%.2f", Double(balance)))
                    #expect(http.requests.count == 2)
                }
            }
            try await box.run([.init(status: 500), .init(status: 500), .json(["balance_infos": [["currency": currency, "total_balance": 22], [:]]])]) { http in
                let item = try await DSHAdapter.fetchSnapshot()
                #expect(item.remainingText.contains("22.00"))
                #expect(http.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-fixture")
            }
        }
        try FileManager.default.removeItem(at: box.home.appendingPathComponent(".dsh/.env"))
        try FileManager.default.removeItem(at: box.home.appendingPathComponent(".dsh/.credentials.yaml"))
        for yaml in ["other:\n  apiKey: sk-wrong\ndeepseek:\n  api_key: sk-right\n", "# comment\ninvalid\nDEEPSEEK_API_KEY: sk-right\n", "other:\n  apiKey: sk-wrong\n"] {
            try box.write(".dsh/settings.yaml", yaml)
            await box.run { _ in
                #expect(DSHAdapter.loadCredentials().refs["DEEPSEEK_API_KEY"] == (yaml.contains("sk-right") ? "sk-right" : nil))
                #expect(outcomeKind(await HoverDataFetcher.fetchDSH()) == "unconfigured")
            }
        }
        try box.json("Library/Application Support/dsh-desktop/desktop/settings.json", ["homeDir": box.home.path])
        await box.run { _ in
            #expect(DSHAdapter.dshHome.path == box.home.path)
            #expect(DSHAdapter.hasDesktopAppInstalled)
        }
        QuotaEnvironment.$environment.withValue(["DSH_HOME": box.home.path]) { #expect(DSHAdapter.dshHome.path == box.home.path) }
    }

    @Test func jsonAndHTTPBoundaries() async throws {
        #expect(JSONUtil.double("nan") == nil)
        #expect(JSONUtil.double(Double.infinity) == nil)
        #expect(JSONUtil.double(NSNull()) == nil)
        #expect(JSONUtil.string("  ") == nil)
        #expect(JSONUtil.string(42) == "42")
        for raw in ["1800000000000", "2030-01-01T00:00:00.123Z", "2030-01-01T00:00:00Z", "2030-01-01 00:00:00", "2030-01-01T00:00:00", "2030-01-01"] { #expect(JSONUtil.parseDate(raw) != nil) }
        #expect(JSONUtil.parseDate("bad") == nil)
        #expect(JSONUtil.parseDate(nil) == nil)
        #expect(JSONUtil.formatPercent(99.9) == "99.9%")
        let box = try TestSandbox()
        try await box.run([.init(nonHTTP: true)]) { _ in
            do { _ = try await AsyncHTTP.getJSON(url: "http://fixture.test", headers: [:]); Issue.record("Expected invalid response") }
            catch let error as BridgeError { #expect(error.message == "响应无效") }
            do { _ = try await AsyncHTTP.getJSON(url: "http://[", headers: [:]); Issue.record("Expected invalid URL") }
            catch let error as BridgeError { #expect(error.message == "URL 无效") }
        }
    }
}
