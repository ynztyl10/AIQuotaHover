import Foundation
import Testing
@testable import AIQuotaHover
@testable import QuotaAdapters

struct ProviderBoundaryTests {
    actor SavedCookies {
        var values: [String: String] = [:]
        func save(_ key: String, _ value: String) { values[key] = value }
    }

    @Test func rotatedCookiesMergeAndPersistOnlyChanges() async throws {
        let box = try TestSandbox()
        for (id, call) in PublicProviderTests.calls where ["gemini", "claude", "cursor"].contains(id) {
            let saved = SavedCookies()
            for cookie in ["a=new; Path=/", "new=value; Path=/", "a=old; Path=/", "a=expired; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Path=/"] {
                var replies: [HTTPFixture.Reply]
                if id == "gemini" { replies = [.json(["data": ["viewer": ["rpcs": ["getUsageInfo": ["pools": [["percentageUsed": 0.5, "poolType": "GXU_WEEKLY"]]]]]]])] }
                else if id == "claude" { replies = [.json([["uuid": "fixture"]]), .json(["five_hour": ["utilization": 20]])] }
                else { replies = [.json(["isUnlimited": true])] }
                replies[replies.count - 1].headers = ["Set-Cookie": cookie]
                try await box.run(replies) { _ in
                    let result = await PublicBalanceProviders.$saveRotatedCookie.withValue({ key, value in await saved.save(key, value) }) {
                        await call("a=old; b=keep; a=old")
                    }
                    _ = try requireQuota(result)
                }
            }
            let values = await saved.values
            #expect(values[id + "Cookie"]?.contains("b=keep") == true)
            #expect(values[id + "Cookie"]?.contains("new=value") == true)
            #expect(values[id + "Cookie"]?.contains("expired") == false)
        }
    }

    @Test func catalogDispatcherUsesScopedProvidersAndCredentials() async throws {
        let box = try TestSandbox()
        await box.run { http in
            for desc in ProviderCatalog.all {
                // The shared Claude actor owns process state; its branch is exercised by model/service tests.
                if desc.id == "claude" { continue }
                let outcome = await PublicBalanceProviders.fetch(for: desc, credentials: [:])
                #expect(outcomeKind(outcome) != "success", "\(desc.id)")
            }
            #expect(http.requests.isEmpty)
        }
        for id in ["dsh", "gemini"] {
            await box.run([.init(status: 401)]) { http in
                let desc = ProviderCatalog.byID[id]!
                let result = await PublicBalanceProviders.fetch(for: desc, credentials: [desc.primarySecretKey!: id == "gemini" ? "a=b" : "fixture"])
                #expect(outcomeKind(result) == "expired")
                #expect(http.requests.count == 1)
            }
        }
    }

    @Test func ghTokenDiscoveryUsesOnlyExplicitExecutableDirectory() async throws {
        let box = try TestSandbox()
        await box.run { _ in #expect(await PublicBalanceProviders.fetchGHCLIToken() == nil) }
        for script in ["#!/bin/sh\nprintf '  fixture-token\\n'\n", "#!/bin/sh\nexit 1\n", "#!/bin/sh\nexit 0\n", "#!/missing-interpreter\n"] {
            try box.write("bin/gh", script)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: box.home.appendingPathComponent("bin/gh").path)
            await QuotaEnvironment.$executableDirectories.withValue([box.home.appendingPathComponent("bin").path]) {
                let token = await PublicBalanceProviders.fetchGHCLIToken()
                #expect(token == (script.contains("fixture-token") ? "fixture-token" : nil))
            }
        }
    }

    @Test func legacyPlanAndMalformedQuotaResponses() async throws {
        let box = try TestSandbox()
        for plan in ["individual", "", "business"] {
            await box.run([.json(["copilot_plan": plan])]) { _ in
                #expect(outcomeKind(await PublicBalanceProviders.fetchCopilot(savedToken: "fixture")) == (plan.isEmpty ? "failure" : "success"))
            }
        }
        for limits: Any in [NSNull(), [["type": "TOKENS_LIMIT"]], [["type": "TIME_LIMIT", "percentage": 25]]] {
            await box.run([.json(["data": ["limits": limits]])]) { _ in
                let expected = (limits as? [[String: Any]])?.first?["type"] as? String == "TIME_LIMIT" ? "success" : "unconfigured"
                #expect(outcomeKind(await PublicBalanceProviders.fetchGLM(apiKey: "fixture")) == expected)
            }
        }
        for input in ["Bearer fixture", "domain=workbuddy.ai||fixture", "domain=codebuddy.cn||cookie=a"] {
            try await box.run([.json(["remainingCredits": 25])]) { http in
                let item = try requireQuota(await PublicBalanceProviders.fetchWorkBuddy(authInput: input))
                #expect(item.id == "workbuddy")
                #expect(http.requests.count == 1)
            }
        }
        for key in ["List", "Items"] {
            await box.run(Array(repeating: .json(["Result": [key: []]]), count: 4)) { _ in
                #expect(outcomeKind(await PublicBalanceProviders.fetchVolcArkPlan(akskInput: "ak:sk")) == "unconfigured")
            }
        }
    }

    @Test func liveSessionConfigurationHasBoundedTimeoutsWithoutMakingRequests() {
        let cfg = PublicBalanceProviders.session.configuration
        #expect(cfg.timeoutIntervalForRequest == 22)
        #expect(cfg.httpMaximumConnectionsPerHost == 4)
        #expect(AsyncHTTP.session.configuration.timeoutIntervalForRequest == 18)
    }
}
