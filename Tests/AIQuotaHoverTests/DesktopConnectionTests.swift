import Foundation
import Testing
@testable import AIQuotaHover
@testable import QuotaAdapters

@MainActor
struct DesktopConnectionTests {
    @Test func authorizationAndFetchHaveDistinctLoadingPhases() async {
        var phases: [DesktopConnectionState] = []
        var fetchedIDs: [String] = []
        let item = QuotaItem(id: "qoder", name: "Qoder", kind: "quota", windowLabel: "积分",
                             remainingPercent: 42, remainingText: "42%", subText: nil, resetsAt: nil, status: "ok")
        let controller = DesktopConnectionController(authorize: { id in
            #expect(id == "qoder")
            #expect(phases == [.authorizing])
            await Task.yield()
            return "available"
        }, fetch: { id in
            #expect(phases == [.authorizing, .loading])
            fetchedIDs.append(id)
            return .success(item)
        })
        let result = await controller.connect("qoder") { phases.append($0) }
        guard case .success(let actual) = result else { Issue.record("Expected quota"); return }
        #expect(actual == item)
        #expect(fetchedIDs == ["qoder"])
    }

    @Test func cancelAndMissingLoginDoNotStartQuotaRequests() async {
        for state in ["cancelled", "needs_authorization", "missing", "invalid"] {
            var phases: [DesktopConnectionState] = []
            let controller = DesktopConnectionController(authorize: { _ in state }, fetch: { _ in
                Issue.record("Must not fetch without authorization")
                return .transientFailure("unexpected")
            })
            let result = await controller.connect("qwenwork") { phases.append($0) }
            #expect(phases == [.authorizing])
            switch (state, result) {
            case ("cancelled", .needsKeychainAuth(let reason)): #expect(reason.contains("取消"))
            case ("needs_authorization", .needsKeychainAuth): break
            case ("missing", .unconfigured): break
            case ("invalid", .authExpired): break
            default: Issue.record("Incorrect result for \(state)")
            }
        }
    }

    @Test func networkFailureAfterAuthorizationIsNotReportedAsSuccess() async {
        let controller = DesktopConnectionController(authorize: { _ in "available" }, fetch: { _ in .transientFailure("离线") })
        let result = await controller.connect("qwenwork") { _ in }
        guard case .transientFailure(let reason) = result else { Issue.record("Expected failure"); return }
        #expect(reason == "离线")
    }

    @Test func oldBackgroundRequestsCannotOverwriteInteractiveResults() {
        var revisions = ProviderUpdateRevisions()
        let beforeAuthorization = revisions.values
        revisions.advance("qoder")
        let duringAuthorization = revisions.values
        revisions.advance("qoder")
        #expect(!revisions.accepts(beforeAuthorization, for: "qoder"))
        #expect(!revisions.accepts(duringAuthorization, for: "qoder"))
        #expect(revisions.accepts(beforeAuthorization, for: "qwenwork"))
        #expect(revisions.accepts(revisions.values, for: "qoder"))
    }

    @Test func qwenWorkRecognizesCurrentAndLegacyAppIdentifiers() {
        #expect(QwenWorkAdapter.bundleIdentifiers.contains("cn.qwenwork.desktop.mac"))
        #expect(QwenWorkAdapter.bundleIdentifiers.contains("com.qwenwork.cn"))
    }
}
