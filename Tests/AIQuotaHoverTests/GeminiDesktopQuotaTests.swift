import Foundation
import Testing
@testable import AIQuotaHover

struct GeminiDesktopQuotaTests {
    let date = Date(timeIntervalSince1970: 1_795_914_000)

    @Test func chineseClientRows() throws {
        let item = try GeminiDesktopQuota.parse([
            "用量限额", "当前用量", "已使用 0%", "重置时间：14:31",
            "每周限额", "已使用 0%", "重置时间：12月 418:31"
        ], at: date)
        #expect(item.subText == "5h 100% · 周 100%")
        #expect(item.quotaDetails == "5h 100% · 重置时间：14:31\n周 100% · 重置时间：12月4日 18:31")
        #expect(item.geminiSyncedAt == date)
        let restored = try JSONDecoder().decode(QuotaItem.self, from: JSONEncoder().encode(item))
        #expect(restored == item)
    }

    @Test func zeroRemainingAndMissingReset() throws {
        let item = try GeminiDesktopQuota.parse(["Weekly limit", "100% used", "Current usage", "7% used", "Resets at 14:31"], at: date)
        #expect(item.remainingPercent == 0)
        #expect(item.windowLabel == "周")
        #expect(item.quotaDetails == "周 0%\n5h 93% · Resets at 14:31")
    }

    @Test func incompleteOrAmbiguousPageDoesNotReplaceSnapshot() {
        for rows in [["20% used"], ["每周限额", "已使用 101%"], ["当前用量", "每周限额", "已使用 0%"],
                     ["Weekly limit", "5% used", "50% used"]] {
            #expect(throws: GeminiDesktopQuota.ReadError.self) { try GeminiDesktopQuota.parse(rows, at: date) }
        }
    }

    @Test @MainActor func launchDoesNotPresentManualCacheAsCurrentQuota() throws {
        let pending = QuotaItem(id: "gemini", name: "Gemini", kind: "quota", windowLabel: "周期",
                                remainingPercent: -1, remainingText: "--", subText: "待同步 · 打开用量限额页",
                                resetsAt: nil, status: "pending", actionKind: "sync_gemini")
        for used in [0, 60, 100] {
            let synced = try GeminiDesktopQuota.parse(["当前用量", "已使用 \(used)%", "每周限额", "已使用 0%"], at: date)
            let restored = QuotaViewModel.mergeCachedWithPlaceholders(cached: [synced], placeholders: [pending])
            #expect(restored.count == 1)
            #expect(restored[0].isPending)
            #expect(restored[0].remainingPercent == -1)
            #expect(restored[0].remainingText == "--")
            #expect(restored[0].geminiSyncedAt == date)
            #expect(restored[0].quotaDetails == synced.quotaDetails)
            #expect(QuotaViewModel.mergeCachedWithPlaceholders(cached: restored, placeholders: [pending]) == restored)
            #expect(restored[0].actionKind == "sync_gemini")
            // A new successful read still presents the measured value, including 100%.
            #expect(!synced.isPending)
            #expect(synced.remainingPercent == Double(100 - used))
        }
        #expect(QuotaViewModel.mergeCachedWithPlaceholders(cached: [], placeholders: [pending]) == [pending])
    }

    @Test @MainActor func launchPreservesAutomaticallyRefreshableCache() {
        let cached = QuotaItem(id: "chatgpt", name: "ChatGPT", kind: "quota", windowLabel: "5h",
                               remainingPercent: 80, remainingText: "80%", subText: nil, resetsAt: nil, status: "ok")
        #expect(QuotaViewModel.mergeCachedWithPlaceholders(cached: [cached], placeholders: [cached]) == [cached])
    }
}
