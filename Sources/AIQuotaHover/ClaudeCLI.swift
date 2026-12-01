import QuotaAdapters
import AppKit
import Darwin
import Foundation
import OSLog

enum ClaudeCLIError: Error { case timeout, failed, outputLimit, loginRequired, unsupportedAccount, cancelled }

/// Bounded child execution. Only explicit login may open the default browser.
enum ClaudeCommand {
    private static let log = Logger(subsystem: "com.local.ai-quota-hover", category: "ClaudeConnection")
    private static let processLock = NSLock()
    private static var processes: [ObjectIdentifier: Process] = [:]
    private static var loginDirectories: [ObjectIdentifier: URL] = [:]

    private static func launch(_ process: Process, loginDirectory: URL?) throws {
        processLock.lock(); defer { processLock.unlock() }
        try Task.checkCancellation()
        try process.run()
        processes[ObjectIdentifier(process)] = process
        loginDirectories[ObjectIdentifier(process)] = loginDirectory
    }
    private static func unregister(_ process: Process) {
        processLock.lock(); defer { processLock.unlock() }
        processes[ObjectIdentifier(process)] = nil
        loginDirectories[ObjectIdentifier(process)] = nil
    }
    static func terminateAll() {
        processLock.lock()
        let running = Array(processes.values)
        let directories = Array(loginDirectories.values)
        processLock.unlock()
        for process in running where process.isRunning {
            let pid = process.processIdentifier
            kill(getpgid(pid) == pid ? -pid : pid, SIGTERM)
        }
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
    }
    static func run(binary: String, arguments: [String], directory: URL, login: Bool = false,
                    terminal: Bool = false, timeout: TimeInterval,
                    onScreen: ((String) -> String?)? = nil,
                    complete: ((String) -> Bool)? = nil,
                    openBrowser: ((URL) async -> Bool)? = nil) async throws -> (Int32, String) {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: binary)
        child.arguments = arguments
        child.currentDirectoryURL = directory
        var env = QuotaEnvironment.environment
        env.removeValue(forKey: "CLAUDECODE")
        env["DISABLE_AUTOUPDATER"] = "1"
        env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        env["TERM"] = "xterm-256color"
        env["LANG"] = "en_US.UTF-8"
        // The app opens the CLI's exact authorization URL through Launch Services.
        // BROWSER has different interpretations across CLI/browser-launcher versions.
        env["BROWSER"] = "/usr/bin/false"
        env["PATH"] = directory.appendingPathComponent("bin").path + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        let loginDirectory = login ? directory.appendingPathComponent("login-" + UUID().uuidString) : nil
        defer { if let loginDirectory { try? FileManager.default.removeItem(at: loginDirectory) } }
        let loginCapture = loginDirectory?.appendingPathComponent("authorization-url")
        if let loginDirectory, let loginCapture {
            try FileManager.default.createDirectory(at: loginDirectory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let opener = loginDirectory.appendingPathComponent("open-authorization")
            // Capture the browser URL, not stdout's separate manual-code fallback URL.
            let script = """
            #!/bin/sh
            set -eu
            umask 077
            printf '%s' "$1" > "$AIQUOTA_LOGIN_CAPTURE.pending"
            /bin/mv -f "$AIQUOTA_LOGIN_CAPTURE.pending" "$AIQUOTA_LOGIN_CAPTURE"
            """
            try script.write(to: opener, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: opener.path)
            env["BROWSER"] = opener.path
            env["AIQUOTA_LOGIN_CAPTURE"] = loginCapture.path
        }
        child.environment = env
        let output = Pipe()
        var master: FileHandle?, slave: FileHandle?
        if terminal {
            var m: Int32 = -1, s: Int32 = -1
            var size = winsize(ws_row: 100, ws_col: 160, ws_xpixel: 0, ws_ypixel: 0)
            guard openpty(&m, &s, nil, nil, &size) == 0 else { throw ClaudeCLIError.failed }
            master = FileHandle(fileDescriptor: m, closeOnDealloc: true)
            slave = FileHandle(fileDescriptor: s, closeOnDealloc: true)
            child.standardInput = slave
            child.standardOutput = slave
            child.standardError = slave
        } else {
            child.standardInput = FileHandle.nullDevice
            child.standardOutput = output
            child.standardError = output
        }
        let reader = master ?? output.fileHandleForReading
        let fd = reader.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        defer {
            unregister(child)
            // Foundation gives the child its own process group. Only signal that owned group.
            if child.isRunning {
                let pid = child.processIdentifier
                let target = getpgid(pid) == pid ? -pid : pid
                kill(target, SIGTERM)
                for _ in 0..<10 {
                    if !child.isRunning { break }
                    usleep(10_000)
                }
                if child.isRunning { kill(target, SIGKILL) }
                child.waitUntilExit()
            }
            try? reader.close()
            try? slave?.close()
        }
        try Task.checkCancellation()
        try launch(child, loginDirectory: loginDirectory)
        try? slave?.close()
        var cursorQueryTail = Data()
        var bytes = Data(), screen = TerminalScreen()
        var openedLogin = false
        var stableText = "", stableSince = ProcessInfo.processInfo.systemUptime
        let deadline = stableSince + timeout
        while true {
            try Task.checkCancellation()
            let wasRunning = child.isRunning
            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                let n = Darwin.read(fd, &buffer, buffer.count)
                if n == 0 { break }
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || (terminal && errno == EIO) { break }
                    throw ClaudeCLIError.failed
                }
                bytes.append(contentsOf: buffer.prefix(n))
                guard bytes.count <= 2_097_152 else { throw ClaudeCLIError.outputLimit }
                if terminal {
                    screen.feed(Array(buffer.prefix(n)))
                    // Ink may ask for cursor position across arbitrary read boundaries.
                    cursorQueryTail.append(contentsOf: buffer.prefix(n))
                    if cursorQueryTail.range(of: Data([27, 91, 54, 110])) != nil {
                        try master?.write(contentsOf: Data("\u{1b}[1;1R".utf8))
                    }
                    cursorQueryTail = Data(cursorQueryTail.suffix(3))
                }
            }
            let text = terminal ? screen.text : String(decoding: bytes, as: UTF8.self)
            if !openedLogin, let loginCapture, let raw = try? String(contentsOf: loginCapture, encoding: .utf8),
               let url = ClaudeLoginURL.parse(raw) {
                openedLogin = true
                // Never log the query: it contains the OAuth state and PKCE challenge.
                log.notice("Opening official Claude authorization page in the default browser")
                let opened: Bool
                if let openBrowser { opened = await openBrowser(url) }
                else { opened = await MainActor.run { NSWorkspace.shared.open(url) } }
                guard opened else { throw ClaudeCLIError.failed }
            }
            if text != stableText { stableText = text; stableSince = ProcessInfo.processInfo.systemUptime }
            if let reply = onScreen?(text) { try master?.write(contentsOf: Data(reply.utf8)) }
            if child.isRunning, complete?(text) == true, ProcessInfo.processInfo.systemUptime - stableSince > 0.7 { return (0, text) }
            if !wasRunning {
                if login { log.notice("Claude login exited: \(child.terminationStatus); authorization page opened: \(openedLogin)") }
                return (child.terminationStatus, text)
            }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw ClaudeCLIError.timeout }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}

enum ClaudeLoginURL {
    static func parse(_ text: String) -> URL? {
        let regex = try! NSRegularExpression(pattern: #"https://[^\s\x1b<>\"']+"#)
        let ns = text as NSString
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let raw = ns.substring(with: match.range)
            guard let parts = URLComponents(string: raw), parts.user == nil, parts.password == nil,
                  let host = parts.host, let url = parts.url else { continue }
            let official = (host == "claude.com" && parts.path == "/cai/oauth/authorize")
                || (["claude.ai", "platform.claude.com", "console.anthropic.com"].contains(host) && parts.path == "/oauth/authorize")
            guard official else { continue }
            guard parts.fragment == nil, parts.port == nil || parts.port == 443 else { continue }
            let params = parts.queryItems ?? []
            guard Set(params.map(\.name)).count == params.count else { continue }
            guard params.contains(where: { $0.name == "response_type" && $0.value == "code" }),
                  params.contains(where: { $0.name == "client_id" && !($0.value ?? "").isEmpty }),
                  params.contains(where: { $0.name == "code_challenge" && !($0.value ?? "").isEmpty }),
                  params.contains(where: { $0.name == "state" && !($0.value ?? "").isEmpty }),
                  let redirect = params.first(where: { $0.name == "redirect_uri" })?.value,
                  let callback = URLComponents(string: redirect), callback.scheme == "http",
                  ["localhost", "127.0.0.1"].contains(callback.host ?? ""), let port = callback.port, (1...65535).contains(port),
                  callback.user == nil, callback.password == nil, callback.fragment == nil,
                  callback.path == "/callback" else { continue }
            return url
        }
        return nil
    }
}

/// Replays cursor updates so an erased percentage cannot survive as a fresh result.
struct TerminalScreen {
    private var rows = Array(repeating: Array(repeating: " ", count: 160), count: 100)
    private var row = 0, column = 0
    private var mode = 0
    private var escape = ""
    private var utf8: [UInt8] = []
    private var utf8Length = 0
    mutating func feed(_ bytes: [UInt8]) {
        for byte in bytes {
            if mode == 3 { if byte == 7 { mode = 0 } else if byte == 27 { mode = 4 }; continue }
            if mode == 4 { mode = byte == 92 ? 0 : 3; continue }
            if mode == 1 {
                if byte == 91 { mode = 2; escape = "" }
                else if byte == 93 { mode = 3 }
                else { mode = 0 }
                continue
            }
            if mode == 2 {
                if (64...126).contains(byte) { control(byte); mode = 0 }
                else if escape.count < 100 { escape.append(Character(UnicodeScalar(byte))) }
                else { mode = 0 }
                continue
            }
            switch byte {
            case 27: mode = 1
            case 13: column = 0
            case 10:
                row += 1
                if row >= 100 { rows.removeFirst(); rows.append(Array(repeating: " ", count: 160)); row = 99 }
            case 8: column = max(0, column - 1)
            case 9: column = min(159, (column / 8 + 1) * 8)
            case 32...255:
                if utf8.isEmpty {
                    utf8Length = byte < 128 ? 1 : (byte < 224 ? 2 : (byte < 240 ? 3 : 4))
                }
                utf8.append(byte)
                if utf8.count == utf8Length {
                    let glyph = String(decoding: utf8, as: UTF8.self)
                    utf8.removeAll(keepingCapacity: true)
                    let scalar = glyph.unicodeScalars.first!
                    if scalar.properties.generalCategory == .nonspacingMark {
                        if column > 0 { rows[row][column - 1] += glyph }
                        continue
                    }
                    let width = (0x1100...0x115F).contains(scalar.value) || (0x2E80...0xA4CF).contains(scalar.value)
                        || (0xAC00...0xD7AF).contains(scalar.value) || (0xF900...0xFAFF).contains(scalar.value)
                        || (0xFF01...0xFF60).contains(scalar.value) || (0x1F300...0x1FAFF).contains(scalar.value) ? 2 : 1
                    if column + width > 160 { column = 0; row = min(99, row + 1) }
                    rows[row][column] = glyph
                    if width == 2 { rows[row][column + 1] = "" }
                    column += width
                }
            default: break
            }
        }
    }
    private mutating func control(_ byte: UInt8) {
        let args = escape.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        let first = args.first ?? 0, amount = max(1, first)
        switch byte {
        case 65: row = max(0, row - amount)
        case 66: row = min(99, row + amount)
        case 67: column = min(159, column + amount)
        case 68: column = max(0, column - amount)
        case 71: column = min(159, amount - 1)
        case 72, 102:
            row = min(99, amount - 1); column = min(159, max(1, args.count > 1 ? args[1] : 1) - 1)
        case 74:
            if first == 2 || first == 3 { rows = Array(repeating: Array(repeating: " ", count: 160), count: 100) }
            else if first == 1 {
                for r in 0..<row { rows[r] = Array(repeating: " ", count: 160) }
                for c in 0..<min(column + 1, 160) { rows[row][c] = " " }
            }
            else if first == 0 {
                if row < 99 { for r in (row + 1)..<100 { rows[r] = Array(repeating: " ", count: 160) } }
                for c in min(column, 159)..<160 { rows[row][c] = " " }
            }
        case 75:
            let range = first == 2 ? 0..<160 : (first == 1 ? 0..<min(160, column + 1) : min(column,159)..<160)
            for c in range { rows[row][c] = " " }
        default: break
        }
    }
    var text: String { rows.map { $0.joined().trimmingCharacters(in: .whitespaces) }.joined(separator: "\n") }
}

enum ClaudeQuotaParser {
    static func parse(_ text: String) -> QuotaItem? {
        struct Window { let label: String; var used: Double?; var reset: String? }
        var windows: [Window] = []
        let regex = try! NSRegularExpression(pattern: #"(?<![\d.\-+])(\d{1,3}(?:\.\d+)?)\s*%\s*used\b"#, options: .caseInsensitive)
        for line in text.components(separatedBy: .newlines) {
            let lower = line.trimmingCharacters(in: .whitespaces).lowercased()
            if lower.hasPrefix("current session") { windows.append(Window(label: "5h")) }
            else if lower.hasPrefix("current week") {
                windows.append(Window(label: lower.contains("sonnet") ? "Sonnet 周" : (lower.contains("opus") ? "Opus 周" : "周")))
            } else if lower.hasPrefix("extra usage") { break }
            guard let i = windows.indices.last else { continue }
            let ns = line as NSString
            for match in regex.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                guard let value = Double(ns.substring(with: match.range(at: 1))) else { return nil }
                guard (0...100).contains(value) else { return nil }
                if let prior = windows[i].used, prior != value { return nil }
                windows[i].used = value
            }
            if lower.contains("resets") { windows[i].reset = line.trimmingCharacters(in: .whitespaces) }
        }
        // Both primary windows must be complete; loading/unknown rows aren't zero usage.
        guard windows.contains(where: { $0.label == "5h" }), windows.contains(where: { $0.label == "周" }),
              Set(windows.map(\.label)).count == windows.count, windows.allSatisfy({ $0.used != nil }),
              let limiting = windows.max(by: { $0.used! < $1.used! }) else { return nil }
        let remaining = 100 - limiting.used!
        let summary = windows.map { "\($0.label) \(Int((100 - $0.used!).rounded()))%" }
        let details = zip(summary, windows).map { $0.0 + ($0.1.reset.map { " · " + $0 } ?? "") }.joined(separator: "\n")
        return QuotaItem(id: "claude", name: "Claude", kind: "quota", windowLabel: limiting.label,
                         remainingPercent: remaining, remainingText: "\(Int(remaining.rounded()))%",
                         subText: summary.first(where: { !$0.hasPrefix(limiting.label + " ") }) ?? "剩余",
                         resetsAt: nil, status: HoverDataFetcher.statusFor(remaining), actionKind: "connect_claude",
                         quotaDetails: details)
    }
}

actor ClaudeCLIService {
    struct Invocation {
        let binary: String
        let arguments: [String]
        let directory: URL
        var login = false
        var terminal = false
        let timeout: TimeInterval
        var onScreen: ((String) -> String?)? = nil
        var complete: ((String) -> Bool)? = nil
    }
    private let defaults: UserDefaults
    private let findBinary: () -> String?
    private let probeDirectory: () throws -> URL
    private let execute: (Invocation) async throws -> (Int32, String)

    init(defaults: UserDefaults = QuotaEnvironment.defaults,
         findBinary: @escaping () -> String? = { ProviderConstants.findExecutable("claude") },
         probeDirectory: @escaping () throws -> URL = { try ClaudeCLIService.directory() },
         execute: @escaping (Invocation) async throws -> (Int32, String) = { request in
             try await ClaudeCommand.run(binary: request.binary, arguments: request.arguments,
                 directory: request.directory, login: request.login, terminal: request.terminal,
                 timeout: request.timeout, onScreen: request.onScreen, complete: request.complete)
         }) {
        self.defaults = defaults; self.findBinary = findBinary
        self.probeDirectory = probeDirectory; self.execute = execute
    }

    static let shared = ClaudeCLIService()
    private var busy = false
    static let connectedKey = "claudeCLIConnected"
    static let setupURL = URL(string: "https://code.claude.com/docs/en/setup")!

    static func directory() throws -> URL {
        let url = QuotaEnvironment.home.appendingPathComponent("Library/Application Support/AIQuotaHover/ClaudeProbe")
        let fm = FileManager.default
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard url.resolvingSymlinksInPath().standardizedFileURL == url.standardizedFileURL else { throw ClaudeCLIError.failed }
        let bin = url.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let opener = bin.appendingPathComponent("open")
        if !fm.fileExists(atPath: opener.path) { try fm.createSymbolicLink(at: opener, withDestinationURL: URL(fileURLWithPath: "/usr/bin/false")) }
        return url
    }

    enum Auth: Equatable { case subscription, loggedOut, other }
    static func auth(_ text: String) throws -> Auth {
        struct Status: Decodable { let loggedIn: Bool; let authMethod: String? }
        guard let data = text.data(using: .utf8), let status = try? JSONDecoder().decode(Status.self, from: data) else { throw ClaudeCLIError.failed }
        if !status.loggedIn { return .loggedOut }
        return status.authMethod == "claude.ai" ? .subscription : .other
    }

    func fetch(interactive: Bool = false, onPhase: @Sendable (DesktopConnectionState) async -> Void = { _ in }) async -> FetchOutcome {
        guard !busy else { return .transientFailure("Claude 正在连接，请稍候") }
        guard interactive || defaults.bool(forKey: Self.connectedKey) else { return .unconfigured("需要支持 Claude Code 的订阅套餐") }
        guard let binary = findBinary() else { return .unconfigured("请先安装 Claude Code") }
        busy = true
        defer { busy = false }
        do {
            let directory = try probeDirectory()
            let flow = ClaudeLoginFlow(
                status: {
                    let result = try await self.execute(Invocation(binary: binary, arguments: ["auth", "status"], directory: directory, timeout: 15))
                    guard result.0 == 0 || result.0 == 1 else { throw ClaudeCLIError.failed }
                    return try Self.auth(result.1)
                },
                login: {
                    let result = try await self.execute(Invocation(binary: binary, arguments: ["auth", "login", "--claudeai"], directory: directory, login: true, timeout: 300))
                    guard result.0 == 0 else { throw ClaudeCLIError.loginRequired }
                })
            try await flow.prepare(interactive: interactive, onPhase: onPhase)
            let args = ["--settings", #"{"disableAllHooks":true,"remoteControlAtStartup":false}"#,
                        "--setting-sources", "", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
                        "--tools", "", "--allowedTools", "", "--no-chrome"]
            var sentUsage = false, acceptedTrust = false, acceptedOnboarding = false, confirmedUsage = false
            let report = try await execute(Invocation(binary: binary, arguments: args, directory: directory, terminal: true, timeout: 45, onScreen: { screen in
                let lower = screen.lowercased()
                // Only trust our own empty probe directory, never a user's project.
                let trustPrompt = lower.contains("trust this folder") || lower.contains("trust this directory")
                if !acceptedTrust, screen.contains(directory.path), trustPrompt {
                    acceptedTrust = true; return "\r"
                }
                if !acceptedOnboarding, lower.contains("press enter to continue"), !lower.contains("login"), !lower.contains("sign in") {
                    acceptedOnboarding = true; return "\r"
                }
                if sentUsage, !confirmedUsage, lower.contains("show plan"), lower.contains("/usage") {
                    confirmedUsage = true; return "\r"
                }
                if !sentUsage, screen.contains("❯"), !trustPrompt, !lower.contains("choose the text style"), !lower.contains("login") {
                    sentUsage = true; return "/usage\r"
                }
                return nil
            }, complete: { ClaudeQuotaParser.parse($0) != nil }))
            guard report.0 == 0, let item = ClaudeQuotaParser.parse(report.1) else { throw ClaudeCLIError.failed }
            defaults.set(true, forKey: Self.connectedKey)
            return .success(item)
        } catch is CancellationError {
            return .transientFailure("已取消 Claude 连接")
        } catch ClaudeCLIError.loginRequired {
            return .authExpired("未完成 Claude Code 授权，请确认账号套餐支持后重试")
        } catch ClaudeCLIError.unsupportedAccount {
            return .unconfigured("当前 CLI 登录方式不支持此接入，请用 claude auth login --claudeai 登录订阅账号")
        } catch ClaudeCLIError.timeout {
            return .transientFailure("Claude 登录或读取超时，请重试")
        } catch {
            return .transientFailure("未读到完整额度，请在 Claude Code 中检查 /usage")
        }
    }
}


// Shared by the live adapter and tests; a status check never implicitly starts login.
struct ClaudeLoginFlow {
    var status: () async throws -> ClaudeCLIService.Auth
    var login: () async throws -> Void

    func prepare(interactive: Bool, onPhase: (DesktopConnectionState) async -> Void) async throws {
        try Task.checkCancellation()
        await onPhase(.checkingLogin)
        var auth = try await status()
        if auth == .loggedOut, interactive {
            await onPhase(.browserLogin)
            try await login()
            try Task.checkCancellation()
            auth = try await status()
        }
        guard auth != .loggedOut else { throw ClaudeCLIError.loginRequired }
        guard auth == .subscription else { throw ClaudeCLIError.unsupportedAccount }
        try Task.checkCancellation()
        await onPhase(.loading)
    }
}
