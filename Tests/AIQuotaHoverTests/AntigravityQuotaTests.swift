import Foundation
import Testing
@testable import AIQuotaHover

struct AntigravityQuotaTests {
    private func report(_ groups: String) -> FetchOutcome {
        AntigravityQuota.parse(Data("""
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":\(groups)}}}
        """.utf8))
    }

    @Test func picksMatchingGroupWindowAndReset() {
        let result = report("""
        [{"name":"Gemini","buckets":[{"window":"weekly","remaining_fraction":0.86}]},
         {"name":"Other models","buckets":[
           {"window":"5h","remaining_fraction":1},
           {"window":"weekly","remaining_fraction":0,"reset_time":"2026-12-01T12:00:00Z"}]}]
        """)
        guard case .success(let item) = result else { Issue.record("Expected a quota"); return }
        #expect(item.remainingPercent == 0)
        #expect(item.subText == "Other models")
        #expect(item.windowLabel == "周")
        #expect(item.resetsAt == ISO8601DateFormatter().date(from: "2026-12-01T12:00:00Z"))
        #expect(item.quotaDetails?.contains("Gemini · 周 · 86%") == true)
    }

    @Test func weeklyOnlyAndMissingReset() {
        let result = report("""
        [{"name":"New group","buckets":[{"window":"weekly","remaining_fraction":0.53},
          {"window":"daily","remaining_fraction":0,"disabled":true},{"window":"5h"},
          {"remaining_fraction":-1},{"remaining_fraction":1.2}]}]
        """)
        guard case .success(let item) = result else { Issue.record("Expected weekly quota"); return }
        #expect(item.remainingText == "53%")
        #expect(item.resetsAt == nil)
    }

    @Test func missingQuotaDoesNotBecomeZero() {
        guard case .transientFailure = report("[]") else { Issue.record("Empty report accepted"); return }
        let reply = Data(#"{"status":"SUCCESS","response":"100%","usage":{"total_tokens":0}}"#.utf8)
        guard case .transientFailure = AntigravityQuota.parse(reply) else { Issue.record("Accepted model reply"); return }
        let expired = Data(#"{"status":"ERROR","error":"authentication required"}"#.utf8)
        guard case .authExpired = AntigravityQuota.parse(expired) else { Issue.record("Missed login error"); return }
    }

    @Test func epochSentinelHasNoCountdown() {
        let result = report("""
        [{"name":"Claude and GPT models","buckets":[
          {"window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]
        """)
        guard case .success(let item) = result else { Issue.record("Lost full bucket"); return }
        #expect(item.resetsAt == nil)
        #expect(item.quotaDetails == "Claude and GPT models · 5h · 100%")
    }

    @Test func versionGate() {
        #expect(AntigravityQuota.supportsUsage("1.1.11\n"))
        #expect(AntigravityQuota.supportsUsage("1.5.19"))
        #expect(!AntigravityQuota.supportsUsage("1.1.10"))
        #expect(!AntigravityQuota.supportsUsage("1.1.11-beta"))
    }

    @Test func cliRefreshAndConfiguration() async throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("agy")
        let settings = directory.appendingPathComponent("settings.json")
        let script = """
        #!/bin/sh
        if [ "$1" = --version ]; then echo 1.5.19; exit 0; fi
        [ "$1" = -p ] && [ "$2" = /usage ] && [ "$AGY_CLI_DISABLE_AUTO_UPDATE" = true ] || exit 1
        echo '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"A","buckets":[{"window":"weekly","remaining_fraction":0.7}]}]}}}'
        """
        try Data(script.utf8).write(to: binary)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        guard case .success(let item) = await AntigravityQuota.fetch(binary: binary.path, settings: settings)
        else { Issue.record("CLI report was lost"); return }
        #expect(item.remainingText == "70%")

        try Data(#"{"disableSlashCommands":true}"#.utf8).write(to: settings)
        guard case .unconfigured = await AntigravityQuota.fetch(binary: binary.path, settings: settings)
        else { Issue.record("Ignored disabled commands"); return }
        try fm.removeItem(at: settings)
        try Data((script.replacingOccurrences(of: "1.5.19", with: "1.1.10")).utf8).write(to: binary)
        guard case .unconfigured = await AntigravityQuota.fetch(binary: binary.path, settings: settings)
        else { Issue.record("Old CLI was allowed to query usage"); return }
        try Data(script.replacingOccurrences(of: "echo '{", with: "exit 2\necho '{").utf8).write(to: binary)
        guard case .transientFailure = await AntigravityQuota.fetch(binary: binary.path, settings: settings)
        else { Issue.record("Failed CLI refresh was treated as fresh"); return }
    }
}
