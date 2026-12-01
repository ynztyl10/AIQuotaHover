import Foundation
import Testing
@testable import AIQuotaHover

@MainActor
struct GeminiSyncControllerTests {
    private func snapshot() throws -> QuotaItem {
        try GeminiDesktopQuota.parse(["当前用量", "已使用 32%", "每周限额", "已使用 10%"], at: Date())
    }

    @Test func authorizedSyncDoesNotPrompt() async throws {
        let expected = try snapshot()
        var prompts = 0
        let controller = GeminiSyncController(isTrusted: { true }, requestPermission: { prompts += 1 }, read: { expected })
        let result = try await controller.sync { _ in }
        #expect(result == expected)
        #expect(prompts == 0)
    }

    @Test func grantResumesTheSameSyncAndPageOpeningUpdatesQuota() async throws {
        let expected = try snapshot()
        var trusted = false
        var prompts = 0
        var reads = 0
        var pageRequests = 0
        let controller = GeminiSyncController(isTrusted: { trusted }, requestPermission: { prompts += 1 }, read: {
            reads += 1
            if reads == 1 { throw GeminiDesktopQuota.ReadError.openLimits }
            return expected
        }, pause: { trusted = true }, permissionAttempts: 2, readAttempts: 2)
        let result = try await controller.sync { if case .waitingForUsagePage = $0 { pageRequests += 1 } }
        #expect(result.remainingPercent == 68)
        #expect(prompts == 1)
        #expect(reads == 2)
        #expect(pageRequests == 1)
    }

    @Test func deniedPermissionNeverReadsAndDoesNotPromptRepeatedly() async {
        var prompts = 0
        var reads = 0
        let controller = GeminiSyncController(isTrusted: { false }, requestPermission: { prompts += 1 }, read: {
            reads += 1
            return try snapshot()
        }, pause: {}, permissionAttempts: 2, readAttempts: 1)
        for _ in 0..<2 {
            do {
                _ = try await controller.sync { _ in }
                Issue.record("Denied permission must fail")
            } catch {
                #expect(error as? GeminiDesktopQuota.ReadError == .permissionRequired)
            }
        }
        #expect(prompts == 1)
        #expect(reads == 0)
    }

    @Test func missingPageHasBoundedRetries() async {
        var reads = 0
        let controller = GeminiSyncController(isTrusted: { true }, requestPermission: {}, read: {
            reads += 1
            throw GeminiDesktopQuota.ReadError.openLimits
        }, pause: {}, readAttempts: 2)
        do {
            _ = try await controller.sync { _ in }
            Issue.record("Missing page must fail")
        } catch {
            #expect(error as? GeminiDesktopQuota.ReadError == .openLimits)
        }
        #expect(reads == 2)
    }

    @Test func cancelledPermissionWaitDoesNotRead() async {
        var reads = 0
        let controller = GeminiSyncController(isTrusted: { false }, requestPermission: {}, read: {
            reads += 1
            return try snapshot()
        }, pause: { throw CancellationError() })
        do {
            _ = try await controller.sync { _ in }
            Issue.record("Cancellation must propagate")
        } catch { #expect(error is CancellationError) }
        #expect(reads == 0)
    }
}
