import Foundation
import Testing
@testable import AIQuotaHover
@testable import QuotaAdapters

extension ClaudeProcessTests {
struct Service {
    @Test func existingSubscriptionReadsUsageAndPersistsOnlySuccess() async throws {
        let box = try TestSandbox()
        let service = ClaudeCLIService(defaults: box.defaults, findBinary: { "fixture" }, probeDirectory: { box.home }, execute: { invocation in
            if invocation.arguments == ["auth", "status"] { return (0, #"{"loggedIn":true,"authMethod":"claude.ai"}"#) }
            #expect(invocation.terminal)
            #expect(invocation.arguments.contains("--strict-mcp-config"))
            #expect(invocation.onScreen?("trust this folder " + box.home.path) == "\r")
            #expect(invocation.onScreen?("trust this folder " + box.home.path) == nil)
            #expect(invocation.onScreen?("press enter to continue") == "\r")
            #expect(invocation.onScreen?("press enter to continue") == nil)
            #expect(invocation.onScreen?("choose the text style ❯") == nil)
            #expect(invocation.onScreen?("❯") == "/usage\r")
            #expect(invocation.onScreen?("/usage show plan") == "\r")
            #expect(invocation.onScreen?("/usage show plan") == nil)
            #expect(invocation.complete?("Loading…") == false)
            #expect(invocation.complete?(ClaudeCLITests.usage) == true)
            return (0, ClaudeCLITests.usage)
        })
        #expect(outcomeKind(await service.fetch()) == "unconfigured")
        let item = try requireQuota(await service.fetch(interactive: true))
        #expect(item.remainingPercent == 19)
        #expect(box.defaults.bool(forKey: ClaudeCLIService.connectedKey))
        #expect(outcomeKind(await service.fetch()) == "success")
    }

    @Test func loginExitAndAccountErrorsNeverPersistConnected() async throws {
        let box = try TestSandbox()
        for scenario in ["no-cli", "directory", "cancel", "timeout", "bad-status", "invalid-json", "api", "logged-out", "login-failure", "bad-usage", "nonzero-usage"] {
            let service = ClaudeCLIService(defaults: box.defaults,
                findBinary: { scenario == "no-cli" ? nil : "fixture" },
                probeDirectory: { if scenario == "directory" { throw ClaudeCLIError.failed }; return box.home },
                execute: { request in
                    if scenario == "cancel" { throw CancellationError() }
                    if scenario == "timeout" { throw ClaudeCLIError.timeout }
                    if request.login { return (scenario == "login-failure" ? 1 : 0, "") }
                    if request.terminal { return (scenario == "nonzero-usage" ? 1 : 0, scenario == "bad-usage" ? "Loading…" : ClaudeCLITests.usage) }
                    if scenario == "bad-status" { return (2, #"{"loggedIn":true,"authMethod":"claude.ai"}"#) }
                    if scenario == "invalid-json" { return (0, "invalid") }
                    if scenario == "api" { return (0, #"{"loggedIn":true,"authMethod":"api_key"}"#) }
                    if ["logged-out", "login-failure"].contains(scenario) { return (1, #"{"loggedIn":false}"#) }
                    return (0, #"{"loggedIn":true,"authMethod":"claude.ai"}"#)
                })
            #expect(outcomeKind(await service.fetch(interactive: true)) != "success", "\(scenario)")
            #expect(!box.defaults.bool(forKey: ClaudeCLIService.connectedKey))
        }
    }

    @Test func privateProbeDirectoryAndSymlinkRejection() async throws {
        let box = try TestSandbox()
        try await box.run { _ in
            let path = try ClaudeCLIService.directory()
            let second = try ClaudeCLIService.directory()
            #expect(second.path == path.path)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path.appendingPathComponent("bin/open").path) == "/usr/bin/false")
            try FileManager.default.removeItem(at: path)
            try FileManager.default.createSymbolicLink(at: path, withDestinationURL: box.home)
            #expect(throws: (any Error).self) { try ClaudeCLIService.directory() }
        }
    }

    @Test func contradictoryPercentagesAndOAuthAmbiguityAreRejected() {
        #expect(ClaudeQuotaParser.parse("Current session\n10% used 20% used\nCurrent week\n0% used") == nil)
        #expect(ClaudeQuotaParser.parse("Current session\n10% used 10% used\nCurrent week\n0% used\nCurrent week (Opus)\n2% used")?.remainingPercent == 90)
        let url = "https://claude.ai/oauth/authorize?client_id=test&response_type=code&code_challenge=test&state=test&redirect_uri=http%3A%2F%2Flocalhost%3A1234%2Fcallback"
        for value in [url + "&state=duplicate", url + "#fragment", url.replacingOccurrences(of: "claude.ai/", with: "claude.ai:444/"), url.replacingOccurrences(of: "1234", with: "0"), url.replacingOccurrences(of: "1234", with: "65536"), url.replacingOccurrences(of: "https://", with: "https://user@"), url.replacingOccurrences(of: "client_id=test", with: "client_id=")] { #expect(ClaudeLoginURL.parse(value) == nil) }
    }

    @Test func processDrainsFinalOutputAndRespectsNonzeroExit() async throws {
        for exitCode in [0, 7] {
            let output = try await ClaudeCommand.run(binary: "/bin/sh", arguments: ["-c", "printf 'final output'; exit \(exitCode)"], directory: FileManager.default.temporaryDirectory, timeout: 2, complete: { _ in true })
            #expect(output.0 == exitCode)
            #expect(output.1 == "final output")
        }
        do { _ = try await ClaudeCommand.run(binary: "/nonexistent-fixture", arguments: [], directory: FileManager.default.temporaryDirectory, timeout: 1); Issue.record("Expected launch failure") } catch {}
        do { _ = try await ClaudeCommand.run(binary: "/usr/bin/yes", arguments: [], directory: FileManager.default.temporaryDirectory, timeout: 5); Issue.record("Expected output limit") }
        catch ClaudeCLIError.outputLimit {} catch { Issue.record("Unexpected \(error)") }
    }

    @Test func terminalCursorMovementErasureAndScroll() {
        var screen = TerminalScreen()
        screen.feed(Array("abc\u{1b}[1D!\u{1b}[2C?\u{1b}[2Bz\u{1b}[1Ax\u{1b}[2Gg\u{1b}[1;1Hh".utf8))
        #expect(screen.text.hasPrefix("hb!"))
        screen.feed(Array("\u{1b}[2;5H\u{1b}[1J".utf8))
        #expect(!screen.text.contains("hb!"))
        screen.feed(Array("\u{1b}[2;1f界e\u{301}\tX\u{8}Y\u{1b}]title\u{7}\u{1b}]other\u{1b}\\".utf8))
        #expect(screen.text.contains("界é"))
        #expect(!screen.text.contains("title"))
        screen.feed(Array("\u{1b}[1K\u{1b}[0J\u{1b}[99;160H界\u{1b}[?25h".utf8))
        screen.feed(Array(String(repeating: "line\r\n", count: 110).utf8))
        #expect(screen.text.components(separatedBy: "\n").count == 100)
        screen.feed(Array("\u{1b}[3J".utf8))
        #expect(screen.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
}
