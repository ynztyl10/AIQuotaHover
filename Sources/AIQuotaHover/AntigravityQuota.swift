import QuotaAdapters
import Darwin
import Foundation

enum AntigravityQuota {
    static let setupURL = URL(string: "https://antigravity.google/docs/cli/tutorial")!

    private struct Report: Decodable {
        let status: String
        let command: Command?
        let error: String?

        struct Command: Decodable {
            let name: String
            let data: Payload
        }
        struct Payload: Decodable {
            let groups: [Group]
        }
        struct Group: Decodable {
            let name: String
            let buckets: [Bucket]
        }
        struct Bucket: Decodable {
            let name: String?
            let window: String?
            let disabled: Bool?
            let remainingFraction: Double?
            let resetTime: String?
        }
    }

    static func parse(_ data: Data) -> FetchOutcome {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let report = try? decoder.decode(Report.self, from: data) else {
            return .transientFailure("无法解析 agy 额度报告")
        }
        guard report.status == "SUCCESS" else { return failure(report.error ?? "") }
        guard let command = report.command, command.name == "usage" else {
            return .transientFailure("agy 未返回额度报告")
        }
        struct Window {
            let group: String
            let label: String
            let percent: Double
            let reset: Date?
        }
        var windows: [Window] = []
        for group in command.data.groups {
            for bucket in group.buckets {
                guard bucket.disabled != true, let fraction = bucket.remainingFraction,
                      (0...1).contains(fraction) else { continue }
                let label: String
                switch bucket.window {
                case "weekly": label = "周"
                case "5h": label = "5h"
                default: label = bucket.window ?? bucket.name ?? "周期"
                }
                // A full, unused bucket can carry the Unix epoch as its reset timestamp.
                let reset = HoverDataFetcher.parseDate(bucket.resetTime).flatMap {
                    $0.timeIntervalSince1970 > 0 ? $0 : nil
                }
                windows.append(Window(group: group.name, label: label, percent: fraction * 100, reset: reset))
            }
        }
        guard let lowest = windows.min(by: { $0.percent < $1.percent }) else {
            return .transientFailure("当前账号未返回可用的额度百分比")
        }
        let details = windows.map { row in
            let reset = row.reset.map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
            return "\(row.group) · \(row.label) · \(Int(row.percent.rounded()))%\(reset)"
        }.joined(separator: "\n")
        return .success(QuotaItem(id: "antigravity", name: "Antigravity", kind: "quota",
                                  windowLabel: lowest.label, remainingPercent: lowest.percent,
                                  remainingText: "\(Int(lowest.percent.rounded()))%", subText: lowest.group,
                                  resetsAt: lowest.reset, status: HoverDataFetcher.statusFor(lowest.percent),
                                  quotaDetails: details))
    }

    private static func failure(_ message: String) -> FetchOutcome {
        let text = message.lowercased()
        if ["authentication required", "not authenticated", "unauthenticated", "sign in",
            "sign-in", "log in", "not logged in", "login required", "oauth"].contains(where: text.contains) {
            return .authExpired("请在终端运行 agy 登录")
        }
        return .transientFailure("agy 查询失败 · 请重试")
    }

    static func supportsUsage(_ version: String) -> Bool {
        let parts = version.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]) else { return false }
        return (major, minor, patch) >= (1, 1, 11)
    }

    static func fetch() async -> FetchOutcome {
        guard let binary = ProviderConstants.findExecutable("agy") else {
            return .unconfigured("请安装 Antigravity CLI")
        }
        let settings = QuotaEnvironment.home
            .appendingPathComponent(".gemini/antigravity-cli/settings.json")
        return await fetch(binary: binary, settings: settings)
    }

    static func fetch(binary: String, settings: URL) async -> FetchOutcome {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            if fm.fileExists(atPath: settings.path) {
                struct Settings: Decodable { let disableSlashCommands: Bool? }
                let config = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: settings))
                if config.disableSlashCommands == true { return .unconfigured("请在 agy 设置中启用斜杠命令") }
            }
            try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: directory) }
            // A passive menu bar refresh must not open an interactive OAuth browser.
            try fm.createSymbolicLink(atPath: directory.appendingPathComponent("open").path,
                                      withDestinationPath: "/usr/bin/false")
            let version = try await run(binary, ["--version"], in: directory, timeout: 5)
            guard version.code == 0, supportsUsage(String(decoding: version.output, as: UTF8.self)) else {
                return .unconfigured("需要 agy 1.1.11 或更高版本")
            }
            let result = try await run(binary, ["-p", "/usage", "--disable-slash-commands=false",
                                                "--output-format", "json", "--print-timeout", "20s"],
                                       in: directory, timeout: 25)
            guard result.code == 0 else {
                return failure(String(decoding: result.diagnostics + result.output, as: UTF8.self))
            }
            return parse(result.output)
        } catch CLIError.timeout {
            return .transientFailure("agy 查询超时 · 请检查终端登录状态")
        } catch {
            return .transientFailure("无法读取 agy 配置或运行 CLI")
        }
    }

    private enum CLIError: Error { case timeout, outputLimit, readFailed }

    private static func run(_ binary: String, _ arguments: [String], in directory: URL, timeout: TimeInterval)
        async throws -> (code: Int32, output: Data, diagnostics: Data) {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: binary)
        child.arguments = arguments
        child.currentDirectoryURL = directory
        var env = QuotaEnvironment.environment
        env["PATH"] = directory.path + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        env["BROWSER"] = "/usr/bin/false"
        env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        child.environment = env
        child.standardInput = FileHandle.nullDevice
        let stdout = Pipe(), stderr = Pipe()
        child.standardOutput = stdout
        child.standardError = stderr
        for pipe in [stdout, stderr] {
            let fd = pipe.fileHandleForReading.fileDescriptor
            guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw CLIError.readFailed }
        }
        try Task.checkCancellation()
        try child.run()
        defer {
            if child.isRunning {
                let pid = child.processIdentifier
                kill(getpgid(pid) == pid ? -pid : pid, SIGKILL)
                child.waitUntilExit()
            }
        }
        var output = Data(), diagnostics = Data()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            let running = child.isRunning
            try drain(stdout, into: &output)
            try drain(stderr, into: &diagnostics)
            if !running { return (child.terminationStatus, output, diagnostics) }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CLIError.timeout }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private static func drain(_ pipe: Pipe, into data: inout Data) throws {
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = read(pipe.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
            if count == 0 { return }
            if count < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN { return }
                throw CLIError.readFailed
            }
            guard data.count + count <= 1_048_576 else { throw CLIError.outputLimit }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
}
