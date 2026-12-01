import AppKit
import Foundation
import Testing
@testable import AIQuotaHover
@testable import QuotaAdapters

@MainActor @Suite(.serialized)
struct ViewModelLifecycleTests {
    actor Counter {
        var value = 0
        func increment() { value += 1 }
    }

    @Test func automaticRefreshTimersSleepWakeAndStop() async throws {
        let box = try TestSandbox(), count = Counter()
        try await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: ["glm"])
            var timers: [Timer] = [], layouts = 0
            let model = QuotaViewModel(prefs: prefs, environment: .init(scheduleTimer: { timers.append($0) }, wakePause: {}, fetch: { _, _ in
                await count.increment(); return .success(ViewTests.quota("glm"))
            }))
            defer { model.stop() }
            model.onLayoutChange = { layouts += 1 }
            try await ModelFlowTests.settle { model.lastUpdated != nil }
            let initial = await count.value
            #expect(initial >= 1)
            #expect(timers.count == 1)
            prefs.refreshIntervalSeconds = 60
            try await ModelFlowTests.settle { timers.count > 1 }
            #expect(!timers[0].isValid)
            #expect(timers.last?.timeInterval == 60)
            let timer = try #require(timers.last)
            timer.fire()
            try await Task.sleep(nanoseconds: 20_000_000)
            let beforeSleep = await count.value
            #expect(beforeSleep > initial)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
            try await Task.sleep(nanoseconds: 10_000_000)
            timer.fire()
            try await Task.sleep(nanoseconds: 10_000_000)
            #expect(await count.value == beforeSleep)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
            for _ in 0..<200 {
                if await count.value > beforeSleep { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            #expect(await count.value > beforeSleep)
            model.setPanelVisible(true)
            let clock = try #require(timers.last)
            model.now = .distantPast
            clock.fire()
            try await ModelFlowTests.settle { model.now > .distantPast }
            model.setPanelVisible(false)
            #expect(!clock.isValid)
            #expect(layouts > 0)
            model.stop()
            #expect(timers.allSatisfy { !$0.isValid })
        }
    }

    @Test func adapterSuccessMappingAndFallbackCarryQuotaKind() async throws {
        let box = try TestSandbox()
        try box.json(AdapterTests.qoder, ["token": "fixture"])
        try box.json(AdapterTests.qwen, ["token": "fixture"])
        try box.write(".dsh/.env", "DEEPSEEK_API_KEY=fixture")
        try await box.run([.json(["userQuota": ["total": 100, "remaining": 40]]), .json(["quota": ["total": 100, "remaining": 60]]), .json(["balance_infos": [["currency": "CNY", "total_balance": 25]]])]) { _ in
            let qoder = try requireQuota(await HoverDataFetcher.fetchQoder())
            let qwen = try requireQuota(await HoverDataFetcher.fetchQwenWork())
            let dsh = try requireQuota(await HoverDataFetcher.fetchDSH())
            #expect(qoder.remainingPercent == 40 && qoder.windowLabel == "积分")
            #expect(qwen.remainingPercent == 60 && qwen.name == "千问Work")
            #expect(dsh.kind == "balance" && dsh.windowLabel == nil)
        }
        try await box.run([.init(status: 401), .json(["data": ["biz_data": ["normal_wallets": [["currency": "CNY", "balance": 10]]]]])]) { _ in
            let item = try requireQuota(await HoverDataFetcher.fetchDSH(webTokenFallback: "fixture"))
            #expect(item.remainingText == "¥10.00")
        }
    }
}
