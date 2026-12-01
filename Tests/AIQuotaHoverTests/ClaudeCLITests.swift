import Darwin
import Foundation
import Testing
@testable import AIQuotaHover

@Suite(.serialized)
struct ClaudeProcessTests {}

typealias ClaudeCLITests = ClaudeProcessTests.CLI

extension ClaudeProcessTests {
struct CLI {
    @Test func opensOnlyTheExactOfficialOAuthURL() {
        let url = "https://claude.ai/oauth/authorize?client_id=test&response_type=code&code_challenge=test&state=test&redirect_uri=http%3A%2F%2Flocalhost%3A1234%2Fcallback"
        #expect(ClaudeLoginURL.parse("Open browser:\n" + url)?.absoluteString == url)
        #expect(ClaudeLoginURL.parse("https://claude.ai/new") == nil)
        #expect(ClaudeLoginURL.parse(url.replacingOccurrences(of: "claude.ai", with: "claude.ai.example.org")) == nil)
        #expect(ClaudeLoginURL.parse(url.replacingOccurrences(of: "/oauth/authorize", with: "/new")) == nil)
        let current = url.replacingOccurrences(of: "claude.ai/oauth", with: "claude.com/cai/oauth")
        #expect(ClaudeLoginURL.parse(current)?.absoluteString == current)
        #expect(ClaudeLoginURL.parse(url.replacingOccurrences(of: "http%3A%2F%2Flocalhost%3A1234%2Fcallback", with: "https%3A%2F%2Fplatform.claude.com%2Foauth%2Fcode%2Fcallback")) == nil)
    }
    static let usage = """
    Current session
    ███░░ 23% used
    Resets 6pm (Asia/Shanghai)
    Current week (all models)
    ███░░ 81% used
    Resets Dec 4 at 6pm (Asia/Shanghai)
    Current week (Sonnet only)
    ░░░░░ 0% used
    Extra usage
    99% used
    """

    @Test func reportsMostConstrainedWindowAndRawResetDetails() throws {
        let item = try #require(ClaudeQuotaParser.parse(Self.usage))
        #expect(item.remainingPercent == 19)
        #expect(item.windowLabel == "周")
        #expect(item.subText == "5h 77%")
        #expect(item.quotaDetails?.contains("Sonnet 周 100%") == true)
        #expect(item.quotaDetails?.contains("Dec 4 at 6pm") == true)
        #expect(item.resetsAt == nil)
    }

    @Test func incompleteInvalidAndDuplicateWindowsNeverBecomeFullQuota() {
        for bad in ["", "Loading usage…", "Current session\n0% used",
                    "Current session\n0% used\nCurrent week\nLoading…",
                    "Current session\n-1% used\nCurrent week\n0% used",
                    "Current session\n101% used\nCurrent week\n0% used",
                    "Current session\n5% used\nCurrent week\n0% used\nCurrent week\n2% used"] {
            #expect(ClaudeQuotaParser.parse(bad) == nil)
        }
        #expect(ClaudeQuotaParser.parse("Current session\n0% used\nCurrent week\n0% used")?.remainingPercent == 100)
    }

    @Test func screenReplaysErasureAndSplitUnicode() {
        var screen = TerminalScreen()
        for byte in "❯ hello\r\nCurrent session\r\n20% used".utf8 { screen.feed([byte]) }
        #expect(screen.text.contains("❯ hello"))
        screen.feed(Array("\r\u{1b}[2KLoading…".utf8))
        #expect(!screen.text.contains("20% used"))
        screen.feed(Array("\u{1b}[2J\u{1b}[H".utf8))
        #expect(screen.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test func authStatusDistinguishesSubscriptionFromAPI() throws {
        #expect(try ClaudeCLIService.auth(#"{"loggedIn":true,"authMethod":"claude.ai"}"#) == .subscription)
        #expect(try ClaudeCLIService.auth(#"{"loggedIn":false,"authMethod":"none"}"#) == .loggedOut)
        #expect(try ClaudeCLIService.auth(#"{"loggedIn":true,"authMethod":"api_key"}"#) == .other)
        #expect(throws: (any Error).self) { try ClaudeCLIService.auth("not JSON") }
    }

    @MainActor @Test func loginPhasesAndExistingLoginReuse() async throws {
        var phases: [DesktopConnectionState] = [], loggedIn = false, loginCalls = 0
        let flow = ClaudeLoginFlow(status: { loggedIn ? .subscription : .loggedOut }, login: {
            loginCalls += 1; loggedIn = true
        })
        try await flow.prepare(interactive: true) { phases.append($0) }
        #expect(phases == [.checkingLogin, .browserLogin, .loading])
        phases = []
        try await flow.prepare(interactive: true) { phases.append($0) }
        #expect(phases == [.checkingLogin, .loading])
        #expect(loginCalls == 1)
        #expect(phases.allSatisfy { $0.isBusy })
    }

    @MainActor @Test func backgroundAndCancelledLoginNeverReachQuotaRead() async {
        var phases: [DesktopConnectionState] = []
        let background = ClaudeLoginFlow(status: { .loggedOut }, login: { Issue.record("Unexpected login") })
        do { try await background.prepare(interactive: false) { phases.append($0) }; Issue.record("Expected login required") }
        catch { #expect(phases == [.checkingLogin]) }
        phases = []
        let cancelled = ClaudeLoginFlow(status: { .loggedOut }, login: { throw CancellationError() })
        do { try await cancelled.prepare(interactive: true) { phases.append($0) }; Issue.record("Expected cancel") }
        catch { #expect(phases == [.checkingLogin, .browserLogin]) }
    }

    @Test func terminalRespondsAndCapturesUsageWithoutSendingAPrompt() async throws {
        let dir = FileManager.default.temporaryDirectory
        var sent = false
        let result = try await ClaudeCommand.run(binary: "/bin/sh", arguments: ["-c", "printf '❯ '; read command; test \"$command\" = /usage || exit 2; printf '\\r\\nCurrent session\\r\\n25%% used\\r\\nCurrent week\\r\\n40%% used\\r\\n'; sleep 5"], directory: dir, terminal: true, timeout: 3, onScreen: { screen in
            guard !sent, screen.contains("❯") else { return nil }
            sent = true; return "/usage\r"
        }, complete: { ClaudeQuotaParser.parse($0) != nil })
        #expect(result.0 == 0)
        #expect(ClaudeQuotaParser.parse(result.1)?.remainingPercent == 60)
    }

    @Test func timeoutAndCancellationReapTheirChild() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for terminal in [false, true] {
            let file = dir.appendingPathComponent("pid")
            let task = Task {
                try await ClaudeCommand.run(binary: "/bin/sh", arguments: ["-c", "echo $$ > pid; exec sleep 20"], directory: dir, terminal: terminal, timeout: terminal ? 10 : 0.2)
            }
            if terminal { try await Task.sleep(nanoseconds: 200_000_000); task.cancel() }
            do { _ = try await task.value; Issue.record("Expected timeout or cancellation") } catch {}
            let pid = try #require(Int32(String(contentsOf: file).trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(kill(pid, 0) == -1)
            #expect(errno == ESRCH)
        }
    }

    @Test func browserBridgeUsesAutomaticURLAndCleansUp() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Claude browser test " + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let automatic = "https://claude.com/cai/oauth/authorize?client_id=test&response_type=code&code_challenge=test&state=test&redirect_uri=http%3A%2F%2Flocalhost%3A1234%2Fcallback"
        var opened: [String] = []
        let result = try await ClaudeCommand.run(binary: "/bin/sh", arguments: ["-c", "printf 'Manual fallback: https://claude.ai/new\\n'; \"$BROWSER\" \"$1\"; sleep 1", "fixture", automatic], directory: dir, login: true, timeout: 3, openBrowser: { url in
            opened.append(url.absoluteString); return true
        })
        #expect(result.0 == 0)
        #expect(opened == [automatic])
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func appShutdownTerminatesOwnedCommand() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let task = Task { try await ClaudeCommand.run(binary: "/bin/sleep", arguments: ["20"], directory: dir, login: true, timeout: 2) }
        try await Task.sleep(nanoseconds: 200_000_000)
        ClaudeCommand.terminateAll()
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        let result = try await task.value
        #expect(result.0 != 0)
    }
}
}
