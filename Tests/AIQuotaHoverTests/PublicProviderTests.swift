import Foundation
import Testing
@testable import AIQuotaHover
@testable import QuotaAdapters

struct PublicProviderTests {
    typealias Call = (String) async -> FetchOutcome
    static let calls: [(String, Call)] = [
        ("chatgpt", PublicBalanceProviders.fetchChatGPTWithWebToken),
        ("gemini", PublicBalanceProviders.fetchGemini), ("claude", PublicBalanceProviders.fetchClaude),
        ("deepseek", PublicBalanceProviders.fetchDeepSeekBalance), ("deepseekWeb", PublicBalanceProviders.fetchDeepSeekWebBalance),
        ("workbuddy", PublicBalanceProviders.fetchWorkBuddy), ("cursor", PublicBalanceProviders.fetchCursor),
        ("copilot", PublicBalanceProviders.fetchCopilot), ("glm", PublicBalanceProviders.fetchGLM),
        ("minimax", PublicBalanceProviders.fetchMiniMax), ("kimi", PublicBalanceProviders.fetchKimi),
        ("volcark", PublicBalanceProviders.fetchVolcArkPlan)
    ]
    static func credential(_ id: String) -> String {
        ["gemini", "claude", "cursor"].contains(id) ? "session=test" : (id == "volcark" ? "test-ak:test-sk" : "test-token")
    }

    @Test func emptyCredentialsNeverRequestNetwork() async throws {
        let box = try TestSandbox()
        try await box.run { http async throws in
            for (id, call) in Self.calls { #expect(outcomeKind(await call(" \n")) == "unconfigured", "\(id)") }
            #expect(http.requests.isEmpty)
            #expect(outcomeKind(await PublicBalanceProviders.fetchVolcArkPlan(akskInput: "only-ak")) == "unconfigured")
            #expect(outcomeKind(await PublicBalanceProviders.fetchClaude(cookieInput: "not-cookie")) == "unconfigured")
            #expect(outcomeKind(await PublicBalanceProviders.fetchGemini(cookieInput: "not-cookie")) == "unconfigured")
            #expect(outcomeKind(await PublicBalanceProviders.fetchCursor(cookieInput: "short")) == "unconfigured")
        }
    }

    @Test func authenticationAndTransportFailuresAreNotFreshQuotas() async throws {
        let box = try TestSandbox()
        for (id, call) in Self.calls {
            for reply in [HTTPFixture.Reply(status: 401), .init(status: 403), .init(status: 429), .init(status: 500),
                          .init(data: Data("not JSON".utf8)), .init(nonHTTP: true), .init(error: URLError(.timedOut))] {
                await box.run(Array(repeating: reply, count: 8)) { http in
                    let result = await call(Self.credential(id))
                    #expect(outcomeKind(result) != "success", "\(id), status \(reply.status)")
                    #expect(!http.requests.isEmpty)
                    if reply.status == 401 { #expect(outcomeKind(result) == "expired", "\(id)") }
                }
            }
        }
    }

    @Test func chatGPTWindowsLocalCredentialsAndFallbacks() async throws {
        let box = try TestSandbox()
        try box.json(".codex/auth.json", ["tokens": ["access_token": "fixture-token", "account_id": "fixture-account"]])
        for config in ["", "# ignored\nchatgpt_base_url='https://chatgpt.com/' # comment", "chatgpt_base_url='https://chat.openai.com/backend-api'", "chatgpt_base_url=''\nchatgpt_base_url='https://proxy.example.test'", "chatgpt_base_url"] {
            try box.write(".codex/config.toml", config)
            try await box.run([.json(["rate_limit": ["primary_window": ["used_percent": 20, "limit_window_seconds": 18000, "reset_at": 1_800_000_000], "secondary_window": ["used_percent": 70, "reset_after_seconds": 100]]])]) { http async throws in
                let item = try requireQuota(await PublicBalanceProviders.fetchChatGPT())
                #expect(item.remainingPercent == 30)
                #expect(item.resetsAt != nil)
                #expect(http.requests.first?.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "fixture-account")
            }
        }
        for reached in [true, false] {
            try await box.run([.json(["rate_limit": ["limit_reached": reached]])]) { _ async throws in
                #expect(try requireQuota(await PublicBalanceProviders.fetchChatGPTWithWebToken("fixture")).remainingPercent == (reached ? 0 : 100))
            }
        }
        await box.run([.json(["rate_limit": [:]])]) { _ in
            #expect(outcomeKind(await PublicBalanceProviders.fetchChatGPTWithWebToken("fixture")) == "failure")
        }
        try await box.run([.init(status: 401), .json(["rate_limit": ["limit_reached": false]])]) { http async throws in
            _ = try requireQuota(await PublicBalanceProviders.fetchChatGPT(webTokenFallback: "old"))
            #expect(http.requests.count == 2)
        }
        try FileManager.default.removeItem(at: box.home.appendingPathComponent(".codex/auth.json"))
        await box.run([.init(status: 401)]) { _ in
            #expect(outcomeKind(await PublicBalanceProviders.fetchChatGPT(webTokenFallback: "old")) == "expired")
            #expect(outcomeKind(await PublicBalanceProviders.fetchChatGPT()) == "unconfigured")
        }
        await box.run([.init(status: 503)]) { http in
            #expect(outcomeKind(await PublicBalanceProviders.fetchChatGPT(webTokenFallback: "old")) == "failure")
            #expect(http.requests.count == 1)
        }
    }

    @Test func geminiEnvelopeAndClaudeOrganizationWindows() async throws {
        let box = try TestSandbox()
        let envelope: [String: Any] = ["data": ["viewer": ["rpcs": ["getUsageInfo": ["pools": [
            ["poolType": "GXU_FIVE_HOURLY", "percentageUsed": 0.25, "gxu": ["windowRefreshesAt": "2030-01-01T00:00:00Z"]],
            ["poolType": "GXU_WEEKLY", "percentageUsed": 0.75]]]]]]]
        for value: Any in [envelope, [envelope]] {
            let json = try JSONSerialization.data(withJSONObject: value)
            try await box.run([.init(data: Data(")]}'\n".utf8) + json)]) { _ async throws in
                let item = try requireQuota(await PublicBalanceProviders.fetchGemini(cookieInput: "a=b"))
                #expect(item.remainingPercent == 25)
            }
        }
        for value: Any in [[:], ["data": ["viewer": NSNull()]], ["data": ["viewer": [:]]], ["data": ["viewer": ["rpcs": ["getUsageInfo": ["pools": []]]]]]] {
            await box.run([.json(value)]) { _ in #expect(outcomeKind(await PublicBalanceProviders.fetchGemini(cookieInput: "a=b")) != "success") }
        }
        await box.run([.init(url: URL(string: "https://accounts.google.com/"))]) { _ in
            #expect(outcomeKind(await PublicBalanceProviders.fetchGemini(cookieInput: "a=b")) == "expired")
        }
        for usage: [String: Any] in [["five_hour": ["utilization": 10, "resets_at": "2030-01-01T00:00:00Z"], "seven_day": ["utilization": 70]], ["five_hour": ["utilization": 100]], [:]] {
            try await box.run([.json([["uuid": "fixture-org"]]), .json(usage)]) { http async throws in
                let result = await PublicBalanceProviders.fetchClaude(cookieInput: "a=b")
                #expect(outcomeKind(result) == (usage.isEmpty ? "unconfigured" : "success"))
                #expect(http.requests.last?.url?.path == "/api/organizations/fixture-org/usage")
            }
        }
        await box.run([.json([["uuid": "fixture-org"]]), .init(status: 500)]) { _ in
            #expect(outcomeKind(await PublicBalanceProviders.fetchClaude(cookieInput: "a=b")) == "failure")
        }
    }

    @Test func deepSeekCurrenciesAndWalletTotals() async throws {
        let box = try TestSandbox()
        for currency in ["CNY", "USD", "EUR"] {
            try await box.run([.json(["balance_infos": [["currency": currency, "total_balance": "12.50"]]])]) { _ async throws in
                let item = try requireQuota(await PublicBalanceProviders.fetchDeepSeekBalance(apiKey: "fixture"))
                #expect(item.kind == "balance")
                #expect(item.remainingText.contains("12.50"))
            }
        }
        for wallets in [[["currency": "CNY", "balance": 10], ["currency": "CNY", "balance": 5]], [["currency": "USD", "balance": 3]], [["currency": "EUR", "balance": 3]], [[:]]] {
            await box.run([.json(["data": ["biz_data": ["normal_wallets": wallets, "bonus_wallets": []]]])]) { _ in
                let result = await PublicBalanceProviders.fetchDeepSeekWebBalance(userToken: "fixture")
                #expect(outcomeKind(result) == (wallets.first?["currency"] as? String == "EUR" || wallets.first?.isEmpty == true ? "unconfigured" : "success"))
            }
        }
    }

    @Test func cursorUnlimitedModernAndLegacyPlans() async throws {
        let box = try TestSandbox()
        for root: [String: Any] in [["isUnlimited": true], ["individualUsage": ["plan": ["totalPercentUsed": 80]]], ["individualUsage": ["plan": ["limit": 1000, "used": 200, "remaining": 700]]], ["individualUsage": ["plan": ["limit": 100, "used": 20]]]] {
            try await box.run([.json(root)]) { http async throws in
                let item = try requireQuota(await PublicBalanceProviders.fetchCursor(cookieInput: "fixture-long-session-token"))
                #expect(item.id == "cursor")
                #expect(http.requests[0].value(forHTTPHeaderField: "Cookie") == "WorkosCursorSessionToken=fixture-long-session-token")
            }
        }
        try await box.run([.json([:]), .json([:]), .json(["gpt-4": ["numRequests": 40, "maxRequestUsage": 100]])]) { _ async throws in
            #expect(try requireQuota(await PublicBalanceProviders.fetchCursor(cookieInput: "a=b")).remainingPercent == 60)
        }
    }

    @Test func copilotPlanKindsRateLimitsAndLocalDiscovery() async throws {
        let box = try TestSandbox()
        for premium: [String: Any] in [["unlimited": true], ["remaining": 3, "entitlement": 10], ["percent_remaining": 42]] {
            try await box.run([.json(["quota_snapshots": ["premium_interactions": premium]])]) { _ async throws in
                #expect(try requireQuota(await PublicBalanceProviders.fetchCopilot(savedToken: "fixture")).id == "copilot")
            }
        }
        await box.run([.init(status: 403, headers: ["X-RateLimit-Remaining": "0"])]) { _ in
            #expect(outcomeKind(await PublicBalanceProviders.fetchCopilot(savedToken: "fixture")) == "failure")
        }
        try box.json(".config/github-copilot/hosts.json", ["github.com": ["oauth_token": "fixture-local"]])
        try await box.run([.json(["quota_snapshots": ["premium_interactions": ["percent_remaining": 70]]])]) { http async throws in
            _ = try requireQuota(await PublicBalanceProviders.fetchCopilot(savedToken: ""))
            #expect(http.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer fixture-local")
        }
        try FileManager.default.removeItem(at: box.home.appendingPathComponent(".config/github-copilot/hosts.json"))
        try box.write(".config/gh/hosts.yml", "github.com:\n  oauth_token: 'fixture-gh'\n")
        await box.run { _ in #expect(PublicBalanceProviders.discoverLocalCopilotToken() == "fixture-gh") }
    }

    @Test func workbuddyScopesPackagesAndRemainingOnly() async throws {
        let box = try TestSandbox()
        let roots: [[String: Any]] = [
            ["data": ["Packages": [["total": 100, "remaining": 30, "ExpireTime": "2030-01-01T00:00:00Z"], ["total": 100, "used": 50]]]],
            ["remainingCredits": 5], ["remainingCredits": 0], ["remainingCredits": 100],
            ["totalCredits": 100, "remainingCredits": 40]]
        for root in roots {
            try await box.run([.json(root)]) { http async throws in
                let item = try requireQuota(await PublicBalanceProviders.fetchWorkBuddy(authInput: "domain=workbuddy.cn||Bearer fixture||cookie=test"))
                #expect(item.id == "workbuddy")
                #expect(http.requests[0].url?.host == "www.workbuddy.cn")
                #expect(http.requests[0].httpMethod == "POST")
            }
        }
        for code in [401, 1001, 503] {
            await box.run(Array(repeating: .json(["code": code]), count: 4)) { _ in
                #expect(outcomeKind(await PublicBalanceProviders.fetchWorkBuddy(authInput: "a=b")) == (code == 503 ? "failure" : "expired"))
            }
        }
    }

    @Test func codingPlanVariants() async throws {
        let box = try TestSandbox()
        for unit in [3, 6, 5, 9] {
            try await box.run([.json(["data": ["limits": [["type": "TIME_LIMIT", "percentage": 99], ["type": "TOKENS_LIMIT", "percentage": 25, "unit": unit, "number": 5], [:]]]])]) { _ async throws in
                #expect(try requireQuota(await PublicBalanceProviders.fetchGLM(apiKey: "fixture")).remainingPercent == 75)
            }
        }
        for code in [401, 1002, 500] {
            await box.run([.json(["code": code])]) { _ in
                #expect(outcomeKind(await PublicBalanceProviders.fetchGLM(apiKey: "fixture")) == (code == 500 ? "failure" : "expired"))
            }
        }
        let minimax: [[String: Any]] = [["current_interval_remaining_percent": 35, "current_weekly_remaining_percent": 80, "remains_time": 1000],
            ["model_remains": [["model_name": "general", "current_interval_usage_count": 10, "current_interval_total_count": 100, "current_weekly_usage_count": 15, "current_weekly_total_count": 100]]]]
        for value in minimax {
            try await box.run([.json(value)]) { _ async throws in #expect(try requireQuota(await PublicBalanceProviders.fetchMiniMax(apiKey: "fixture")).id == "minimax") }
        }
        for value: [String: Any] in [[:], ["base_resp": ["status_code": 1004]], ["base_resp": ["status_code": 500]]] {
            await box.run([.json(value), .json(value)]) { _ in #expect(outcomeKind(await PublicBalanceProviders.fetchMiniMax(apiKey: "fixture")) != "success") }
        }
        try await box.run([.json(["usage": ["limit": 100, "remaining": 70], "limits": [["detail": ["limit": 100, "remaining": 30], "window": ["duration": 300]], [:]]])]) { _ async throws in
            #expect(try requireQuota(await PublicBalanceProviders.fetchKimi(apiKey: "fixture")).remainingPercent == 30)
        }
        try await box.run([.json([:]), .json(["data": ["available_balance": 14]])]) { _ async throws in
            #expect(try requireQuota(await PublicBalanceProviders.fetchKimi(apiKey: "fixture")).kind == "balance")
        }
    }

    @Test func volcArkSignedSeatRequestsAndBusinessErrors() async throws {
        let box = try TestSandbox()
        let seat = HTTPFixture.Reply.json(["Result": ["Items": [["SeatID": "fixture-seat"]]]])
        try await box.run([seat, .json(["Result": ["ShortTermUsage": 10, "WeeklyUsage": 35, "MonthlyUsage": 90]])]) { http async throws in
            #expect(try requireQuota(await PublicBalanceProviders.fetchVolcArkPlan(akskInput: "ak:sk")).remainingPercent == 10)
            #expect(http.requests.count == 2)
            #expect(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization")?.hasPrefix("HMAC-SHA256 Credential=ak/") == true })
            #expect(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Content-Sha256")?.count == 64 })
        }
        for (code, kind) in [("SignatureInvalid", "expired"), ("Throttled", "failure"), ("NoPlan", "unconfigured")] {
            await box.run([seat, .json(["ResponseMetadata": ["Error": ["Code": code, "Message": "fixture"]]])]) { _ in
                #expect(outcomeKind(await PublicBalanceProviders.fetchVolcArkPlan(akskInput: "ak:sk")) == kind)
            }
        }
        await box.run([.json(["ResponseMetadata": ["Error": ["Code": "AuthInvalid"]]])]) { _ in
            #expect(outcomeKind(await PublicBalanceProviders.fetchVolcArkPlan(akskInput: "ak:sk")) == "expired")
        }
        for reply in [HTTPFixture.Reply.json([:]), .json(["Result": [:]]), .init(status: 500), .init(status: 401)] {
            await box.run([seat, reply]) { _ in #expect(outcomeKind(await PublicBalanceProviders.fetchVolcArkPlan(akskInput: "ak:sk")) != "success") }
        }
    }
}
