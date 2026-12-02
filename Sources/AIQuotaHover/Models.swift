import AppKit
import Combine
import Darwin
import Foundation
import QuotaAdapters
import SwiftUI

struct QuotaItem: Identifiable, Equatable, Codable {
    let id: String
    let name: String
    let kind: String          // "quota" | "balance"
    let windowLabel: String?
    let remainingPercent: Double
    let remainingText: String
    var subText: String?
    let resetsAt: Date?
    let status: String        // "ok" | "warning" | "critical" | "pending"
    var isStale: Bool = false
    var actionKind: String? = nil
    var quotaDetails: String? = nil
    var geminiSyncedAt: Date? = nil

    var isPending: Bool {
        status == "pending" || !remainingPercent.isFinite || remainingPercent < 0
    }

    var actionButtonTitle: String? {
        switch actionKind {
        case "check_quota": return "读取额度…"
        case "connect_claude": return "连接 Claude Code"
        case "setup_agy": return "接入说明"
        case "sync_gemini": return "从 Gemini 同步"
        case "login_claude", "login_chatgpt", "login_cursor", "login_deepseek", "login_workbuddy":
            return "立即登录"
        case "connect_copilot":
            return "一键连接"
        case "auth_desktop":
            return "一键授权"
        case "open_app":
            return "打开登录"
        case "open_settings":
            return "填入 Key"
        case "configure_token": return "修改 Token"
        case "retry", "retry_login":
            return "重试"
        default:
            return nil
        }
    }

    var actionSymbolName: String {
        switch actionKind {
        case "check_quota": return "arrow.clockwise"
        case "connect_claude": return "person.badge.key.fill"
        case "sync_gemini": return "arrow.clockwise"
        case "login_claude", "login_chatgpt", "login_cursor", "login_deepseek", "login_workbuddy":
            return "person.badge.key.fill"
        case "connect_copilot":
            return "bolt.horizontal.circle.fill"
        case "auth_desktop":
            return "lock.open.fill"
        case "open_app":
            return "arrow.up.forward.app.fill"
        case "open_settings", "configure_token":
            return "key.fill"
        case "retry", "retry_login":
            return "arrow.clockwise"
        default:
            return "gearshape.fill"
        }
    }

    var clampedFraction: Double {
        guard !isPending else { return 0 }
        return min(1.0, max(0.0, remainingPercent / 100.0))
    }

    var accentColor: Color {
        if isPending { return Color.secondary.opacity(0.45) }
        switch status {
        case "critical": return Color(red: 1.00, green: 0.27, blue: 0.27)
        case "warning":  return Color(red: 1.00, green: 0.64, blue: 0.12)
        default:         return Color(red: 0.16, green: 0.80, blue: 0.52)
        }
    }

    func countdownString(from now: Date) -> String {
        if isStale { return "更新失败 · 显示上次缓存" }
        if kind == "balance" { return subText ?? "长期有效" }
        if id == "claude", !isPending, resetsAt == nil { return "悬停查看重置时间" }
        guard let target = resetsAt else {
            return isPending ? (subText ?? "待连接账号") : "周期自动刷新"
        }
        let diff = Int(target.timeIntervalSince(now))
        if diff <= 0 { return "即将刷新" }
        let days = diff / 86400
        let hours = (diff % 86400) / 3600
        let mins = (diff % 3600) / 60
        if days > 0 {
            return hours > 0 ? "\(days)天\(hours)小时后刷新" : "\(days)天后刷新"
        } else if hours > 0 {
            return "\(hours)小时\(String(format: "%02d", mins))分后刷新"
        } else {
            return "\(max(1, mins))分钟后刷新"
        }
    }
}

private struct PersistedSnapshotCache: Codable {
    let updatedAt: Date
    let items: [QuotaItem]
}

@MainActor
final class AppPreferences: ObservableObject {
    static let shared = AppPreferences()

    private var suppressChangeNotification = false
    private var debounceWork: DispatchWorkItem?

    @Published private(set) var enabledIDs: Set<String>
    @Published private(set) var credentials: [String: String]
    private(set) var credentialRevisions: [String: Int] = [:]

    @Published var showPercentInMenuBar: Bool {
        didSet {
            defaults.set(showPercentInMenuBar, forKey: "pref.menubar.showPercent")
            scheduleNotify(immediate: true)
        }
    }
    @Published var refreshIntervalSeconds: Int {
        didSet {
            defaults.set(refreshIntervalSeconds, forKey: "pref.refreshInterval")
            scheduleNotify(immediate: true)
        }
    }
    @Published var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: "pref.launchAtLogin")
            Self.updateLaunchAgent(enabled: launchAtLogin)
        }
    }
    @Published var providerOrder: [String] {
        didSet {
            defaults.set(providerOrder, forKey: "pref.provider.order")
            onOrderChange?()
        }
    }

    var onChange: (() -> Void)?
    var onCredentialChange: ((String) -> Void)?
    var onOrderChange: (() -> Void)?

    static var appConfigDir: URL {
        QuotaEnvironment.home
            .appendingPathComponent(".config/ai-quota-hover")
    }

    private static var secretsFileURL: URL {
        appConfigDir.appendingPathComponent("secrets.json")
    }

    static var snapshotCacheURL: URL {
        appConfigDir.appendingPathComponent("snapshot-cache.json")
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = QuotaEnvironment.defaults) {
        self.defaults = defaults
        let d = defaults
        let loadedSecrets = (try? Data(contentsOf: Self.secretsFileURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }
            ?? [:]
        self.credentials = loadedSecrets

        let scan = LocalAppScanResult.scan()
        let hasExistingPrefs = ProviderCatalog.all.contains { d.object(forKey: "pref.show.\($0.id)") != nil }

        var initialEnabled = Set<String>()
        for desc in ProviderCatalog.all {
            let legacyKey = "pref.show.\(desc.id)"
            if let explicit = d.object(forKey: legacyKey) as? Bool {
                if explicit { initialEnabled.insert(desc.id) }
                continue
            }
            // First-run smart auto-enable based on existing credentials or local installation
            let hasPrimary = desc.primarySecretKey.map { !(loadedSecrets[$0] ?? "").isEmpty } ?? false
            let hasSecondary = desc.secondarySecretKey.map { !(loadedSecrets[$0] ?? "").isEmpty } ?? false
            if hasPrimary || hasSecondary {
                initialEnabled.insert(desc.id)
                continue
            }
            switch desc.id {
            case "chatgpt":
                if scan.hasCodexAuth || (!hasExistingPrefs && scan.installedIDs.isEmpty) {
                    initialEnabled.insert(desc.id)
                }
            case "claude":
                if scan.hasClaudeCodeCreds { initialEnabled.insert(desc.id) }
            case "copilot":
                if !hasExistingPrefs && scan.hasCopilotToken { initialEnabled.insert(desc.id) }
            case "qoder", "qwenwork", "dsh", "gemini":
                if scan.isInstalled(desc.id) { initialEnabled.insert(desc.id) }
            default:
                break
            }
        }
        self.enabledIDs = initialEnabled

        self.showPercentInMenuBar = d.object(forKey: "pref.menubar.showPercent") as? Bool ?? true
        let savedInterval = d.integer(forKey: "pref.refreshInterval")
        self.refreshIntervalSeconds = savedInterval >= 30 ? savedInterval : 120
        self.launchAtLogin = d.object(forKey: "pref.launchAtLogin") as? Bool ?? true
        self.providerOrder = (d.array(forKey: "pref.provider.order") as? [String]) ?? ProviderCatalog.defaultOrder
    }

    func isProviderEnabled(_ id: String) -> Bool {
        enabledIDs.contains(id)
    }

    func setProviderEnabled(_ id: String, _ enabled: Bool) {
        guard ProviderCatalog.byID[id] != nil else { return }
        if enabled {
            enabledIDs.insert(id)
        } else {
            enabledIDs.remove(id)
        }
        defaults.set(enabled, forKey: "pref.show.\(id)")
        scheduleNotify(immediate: true)
    }

    func credential(for key: String?) -> String {
        guard let key else { return "" }
        return credentials[key] ?? ""
    }

    func setCredential(_ value: String, for key: String, immediate: Bool = false) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if credentials[key] == trimmed { return }
        credentialRevisions[key, default: 0] += 1
        credentials[key] = trimmed
        persistSecrets()
        onCredentialChange?(key)
        scheduleNotify(immediate: immediate)
    }

    func updateRotatedCookieSilently(secretKey: String, newHeader: String) {
        let trimmed = newHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, credentials[secretKey] != trimmed else { return }
        suppressChangeNotification = true
        defer { suppressChangeNotification = false }
        credentials[secretKey] = trimmed
        persistSecrets()
    }

    var normalizedProviderOrder: [String] {
        let validIDs = ProviderCatalog.defaultOrder
        let validSet = Set(validIDs)
        var seen = Set<String>()
        var result: [String] = []
        for id in providerOrder where validSet.contains(id) && seen.insert(id).inserted {
            result.append(id)
        }
        for id in validIDs where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }

    func moveProvider(fromID: String, toID: String) {
        guard fromID != toID else { return }
        var order = normalizedProviderOrder
        guard let fromIdx = order.firstIndex(of: fromID),
              let toIdx = order.firstIndex(of: toID)
        else { return }
        let moved = order.remove(at: fromIdx)
        order.insert(moved, at: toIdx)
        providerOrder = order
    }

    private func scheduleNotify(immediate: Bool) {
        guard !suppressChangeNotification else { return }
        debounceWork?.cancel()
        if immediate {
            onChange?()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.onChange?()
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func persistSecrets() {
        let dir = Self.appConfigDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: credentials, options: [.sortedKeys]) {
            try? data.write(to: Self.secretsFileURL, options: [.atomic])
            chmod(Self.secretsFileURL.path, 0o600)
        }
    }

    nonisolated static func normalizedCookieHeader(from input: String) -> String? {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        let isCurlCommand = s.lowercased().hasPrefix("curl ") || s.contains(" -H ") || s.contains(" -b ") || s.contains(" --cookie ")
        if isCurlCommand {
            let patterns = [
                #"(?i)-H\s+\$?['"]cookie:\s*([^'"]+)['"]"#,
                #"(?i)(?:^|\s)(?:-b|--cookie)\s+\$?['"]([^'"]+)['"]"#
            ]
            for pat in patterns {
                if let regex = try? NSRegularExpression(pattern: pat),
                   let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                   match.numberOfRanges >= 2,
                   let valRange = Range(match.range(at: 1), in: s)
                {
                    let cleaned = sanitizeHeaderValue(String(s[valRange]))
                    if cleaned.contains("=") { return cleaned }
                }
            }
            return nil
        }

        var raw = s
        if raw.lowercased().hasPrefix("cookie:") {
            raw = String(raw.dropFirst(7))
        }
        let cleaned = sanitizeHeaderValue(raw)
        return cleaned.contains("=") ? cleaned : nil
    }

    nonisolated private static func sanitizeHeaderValue(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func updateLaunchAgent(enabled: Bool) {
        let plist = QuotaEnvironment.home
            .appendingPathComponent("Library/LaunchAgents/com.local.ai-quota-hover.plist")
        if enabled {
            let dir = plist.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let execPath = Bundle.main.executablePath ?? "/Applications/AIQuotaHover.app/Contents/MacOS/AIQuotaHover"
            let content = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
              <key>Label</key>
              <string>com.local.ai-quota-hover</string>
              <key>ProgramArguments</key>
              <array>
                <string>\(execPath)</string>
              </array>
              <key>RunAtLoad</key>
              <true/>
            </dict>
            </plist>
            """
            try? content.data(using: .utf8)?.write(to: plist, options: [.atomic])
        } else {
            try? FileManager.default.removeItem(at: plist)
        }
    }
}

enum HoverDataFetcher {
    static func parseDate(_ any: Any?) -> Date? {
        if let num = doubleVal(any) {
            if num > 1_000_000_000_000 {
                return Date(timeIntervalSince1970: num / 1000.0)
            } else if num > 1_000_000_000 {
                return Date(timeIntervalSince1970: num)
            }
        }
        guard let s = any as? String, !s.isEmpty else { return nil }
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: s) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: s)
    }

    static func doubleVal(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue.isFinite ? n.doubleValue : nil }
        if let s = any as? String, let v = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), v.isFinite {
            return v
        }
        return nil
    }

    static func safeInt(_ any: Any?) -> Int? {
        guard let v = doubleVal(any),
              v.isFinite,
              v >= -1_000_000_000_000,
              v <= 1_000_000_000_000
        else { return nil }
        return Int(v.rounded())
    }

    static func statusFor(_ rem: Double) -> String {
        if rem <= 12 { return "critical" }
        if rem <= 30 { return "warning" }
        return "ok"
    }

    static func windowTag(minutes: Int?) -> String {
        guard let m = minutes, m > 0 else { return "周期" }
        if m <= 360 { return "\(max(1, m / 60))h" }
        if m <= 1500 { return "日" }
        if m <= 11000 { return "周" }
        return "月"
    }

    static func formatInt(_ v: Double) -> String {
        let fmt = NumberFormatter()
        fmt.numberStyle = .decimal
        fmt.maximumFractionDigits = 0
        return fmt.string(from: NSNumber(value: v.rounded())) ?? String(format: "%.0f", v)
    }

    private static func mapBridgeError(_ error: Error) -> FetchOutcome {
        if let be = error as? BridgeError {
            switch be {
            case .needsAuthorization(let m): return .needsKeychainAuth(m)
            case .notConfigured(let m):      return .unconfigured(m)
            case .unauthorized(let m):       return .authExpired(m)
            case .network(let m), .parse(let m): return .transientFailure(m)
            }
        }
        return .transientFailure("本地读取异常")
    }

    private static func toQuotaItem(_ snap: DesktopQuotaSnapshot, id: String, name: String, windowLabel: String?) -> QuotaItem {
        QuotaItem(
            id: id,
            name: name,
            kind: snap.isBalance ? "balance" : "quota",
            windowLabel: snap.isBalance ? nil : windowLabel,
            remainingPercent: snap.remainingPercent,
            remainingText: snap.remainingText,
            subText: snap.subText,
            resetsAt: snap.resetsAt,
            status: snap.status,
            isStale: false
        )
    }

    static func fetchQoder() async -> FetchOutcome {
        do {
            let snap = try await QoderAdapter.fetchSnapshot()
            return .success(toQuotaItem(snap, id: "qoder", name: "Qoder", windowLabel: "积分"))
        } catch {
            return mapBridgeError(error)
        }
    }

    static func fetchQwenWork() async -> FetchOutcome {
        do {
            let snap = try await QwenWorkAdapter.fetchSnapshot()
            return .success(toQuotaItem(snap, id: "qwenwork", name: "千问Work", windowLabel: "积分"))
        } catch {
            return mapBridgeError(error)
        }
    }

    static func fetchDSH(webTokenFallback: String = "") async -> FetchOutcome {
        do {
            let snap = try await DSHAdapter.fetchSnapshot()
            return .success(toQuotaItem(snap, id: "dsh", name: "DSH", windowLabel: nil))
        } catch {
            if !webTokenFallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return await PublicBalanceProviders.fetchDeepSeekWebBalance(userToken: webTokenFallback)
            }
            return mapBridgeError(error)
        }
    }

}

@MainActor
final class QuotaViewModel: ObservableObject {
    @Published var items: [QuotaItem] = []
    @Published var lastUpdated: Date? = nil
    @Published var isRefreshing: Bool = false
    @Published var isPinned: Bool = false
    @Published var isShowingSettings: Bool = false
    @Published var settingsPage: String = "add" // "add" | "settings"
    @Published var focusedProviderID: String? = nil
    @Published var isPerformingModalAction: Bool = false
    @Published var holdPanelUntil: Date = .distantPast
    @Published var now: Date = Date()
    @Published private(set) var geminiSyncHint: String?
    @Published private(set) var readingGemini = false
    @Published private(set) var desktopConnectionStates: [String: DesktopConnectionState] = [:]
    @Published private(set) var claudeRefreshState: DesktopConnectionState?
    private var claudeConnectionTask: Task<Void, Never>?
    private var claudeBackgroundTask: Task<FetchOutcome, Never>?
    private var retiringClaudeConnectionTask: Task<Void, Never>?
    private var copilotConnectionTask: Task<Void, Never>?
    private var webLoginAttempts: [String: UUID] = [:]
    @Published private var refreshingProviderIDs: Set<String> = []
    func connectionState(for id: String) -> DesktopConnectionState? {
        if let state = desktopConnectionStates[id], state.isBusy { return state }
        return (id == "claude" ? claudeRefreshState : nil)
            ?? (refreshingProviderIDs.contains(id) ? .restoringConnection : nil)
            ?? desktopConnectionStates[id]
            ?? (items.contains { $0.id == id && $0.isPending && $0.actionKind == "check_quota" } ? .restoringConnection : nil)
    }
    private let desktopConnectionController: DesktopConnectionController
    private let claudeService: ClaudeCLIService
    private let environment: Environment
    private var providerRevisions = ProviderUpdateRevisions()
    private var membershipVersions: [String: UInt64] = [:]
    private let geminiSyncController: GeminiSyncController
    private var geminiSyncTask: Task<Void, Never>?

    var onStatusChange: ((QuotaItem?) -> Void)?
    var onLayoutChange: (() -> Void)?
    var onRequestKeyFocus: (() -> Void)?
    var onReleaseKeyFocus: (() -> Void)?
    var onEnsurePanelVisible: (() -> Void)?
    var onExitInlineSettings: (() -> Void)?

    private var refreshTimer: Timer?
    private var clockTimer: Timer?
    private var wakeObservers: [NSObjectProtocol] = []
    private var isSystemSleeping = false
    private var needsFollowUpRefresh = false
    private var lastRefreshAttemptAt: Date = .distantPast
    let prefs: AppPreferences
    private let automaticallyRefresh: Bool

    struct Environment {
        var scheduleTimer: @MainActor (Timer) -> Void = { RunLoop.main.add($0, forMode: .common) }
        var wakePause: () async throws -> Void = { try await Task.sleep(nanoseconds: 3_500_000_000) }
        var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
        var findExecutable: (String) -> String? = ProviderConstants.findExecutable
        var fetch: @Sendable (ProviderDescriptor, [String: String]) async -> FetchOutcome = { await PublicBalanceProviders.fetch(for: $0, credentials: $1) }
        var ghToken: () async -> String? = { await PublicBalanceProviders.fetchGHCLIToken() }
        var webLogin: @MainActor (WebLoginProvider, Bool, @escaping (DesktopConnectionState?) -> Void, @escaping (QuotaItem) -> Void) -> Void = { WebLoginController.shared.presentLogin(for: $0, switchAccount: $1, onState: $2, onSuccess: $3) }
        var openGemini: () -> Void = {
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: GeminiDesktopQuota.bundleID).first { running.activate() }
            else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: GeminiDesktopQuota.bundleID) { NSWorkspace.shared.open(url) }
        }
        var cancelWebLogin: @MainActor (String) -> Void = { WebLoginController.shared.cancelLogin(forProviderID: $0) }
        var clientURL: (String) -> URL? = { id in
            guard let desc = ProviderCatalog.byID[id], case .desktopKeychain(let bundles, let names) = desc.authStyle else { return nil }
            return ProviderConstants.findInstalledAppURL(bundleIDs: bundles, appNames: names)
        }
        var openClient: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    }

    init(prefs suppliedPreferences: AppPreferences? = nil, automaticallyRefresh: Bool = true,
         desktopController: DesktopConnectionController? = nil, geminiController: GeminiSyncController? = nil,
         claudeService: ClaudeCLIService = .shared, environment: Environment = Environment()) {
        self.desktopConnectionController = desktopController ?? DesktopConnectionController()
        self.geminiSyncController = geminiController ?? GeminiSyncController()
        self.claudeService = claudeService
        self.environment = environment
        let prefs = suppliedPreferences ?? .shared
        self.prefs = prefs
        self.automaticallyRefresh = automaticallyRefresh
        if let cached = Self.loadDiskCache() {
            self.items = Self.mergeCachedWithPlaceholders(cached: cached.items, placeholders: Self.buildPlaceholders(prefs: prefs))
            self.lastUpdated = cached.updatedAt
        } else {
            self.items = Self.buildPlaceholders(prefs: prefs)
        }
        self.items = self.items.map { item in
            guard item.actionKind == "open_app", !canOpenProviderClient(item.id), let desc = ProviderCatalog.byID[item.id] else { return item }
            return Self.makePlaceholder(for: desc, label: "未安装", subText: "请先安装并登录 \(desc.shortName) 客户端", actionKind: nil)
        }

        prefs.onCredentialChange = { [weak self] key in
            guard let self else { return }
            for desc in ProviderCatalog.all where [desc.primarySecretKey, desc.secondarySecretKey].contains(key) {
                self.providerRevisions.advance(desc.id)
                if let index = self.items.firstIndex(where: { $0.id == desc.id }) {
                    self.items[index] = Self.makePlaceholder(for: desc, subText: "正在检查新配置", actionKind: Self.defaultActionKind(for: desc, outcome: nil))
                }
            }
            Self.saveDiskCache(items: self.items, updatedAt: self.lastUpdated ?? Date())
            self.onStatusChange?(self.mostUrgentItem)
        }
        prefs.onChange = { [weak self] in
            guard let strongSelf = self else { return }
            Task { @MainActor in
                if !strongSelf.prefs.isProviderEnabled("claude") { strongSelf.cancelClaudeConnection() }
                guard strongSelf.automaticallyRefresh else { return }
                strongSelf.restartRefreshTimer()
                await strongSelf.refresh(force: true)
                strongSelf.onLayoutChange?()
            }
        }
        prefs.onOrderChange = { [weak self] in
            self?.reorderItemsInPlace()
        }

        guard automaticallyRefresh else { return }
        setupSleepWakeLifecycle()
        restartRefreshTimer()

        Task { @MainActor in
            await refresh(force: true)
        }
    }

    func stop() {
        copilotConnectionTask?.cancel()
        geminiSyncTask?.cancel()
        claudeConnectionTask?.cancel()
        claudeBackgroundTask?.cancel()
        retiringClaudeConnectionTask?.cancel()
        refreshTimer?.invalidate()
        refreshTimer = nil
        clockTimer?.invalidate()
        clockTimer = nil
        let nc = NSWorkspace.shared.notificationCenter
        for obs in wakeObservers {
            nc.removeObserver(obs)
        }
        wakeObservers.removeAll()
    }

    func openInlineSettings() {
        settingsPage = "add"
        focusedProviderID = nil
        withAnimation(.easeInOut(duration: 0.16)) { isShowingSettings = true }
        onLayoutChange?()
    }

    func openAddAgentCatalog() {
        settingsPage = "add"
        focusedProviderID = nil
        withAnimation(.easeInOut(duration: 0.16)) { isShowingSettings = true }
        onLayoutChange?()
    }

    func openSettings(focusing providerID: String? = nil) {
        settingsPage = "settings"
        focusedProviderID = providerID
        withAnimation(.easeInOut(duration: 0.16)) { isShowingSettings = true }
        onLayoutChange?()
    }

    func closeInlineSettings() {
        onReleaseKeyFocus?()
        focusedProviderID = nil
        holdPanelUntil = Date().addingTimeInterval(1.2)
        withAnimation(.easeInOut(duration: 0.16)) { isShowingSettings = false }
        onExitInlineSettings?()
        onLayoutChange?()
    }

    func applyInteractiveLoginResult(_ freshItem: QuotaItem, refreshOthers: Bool = true) {
        guard prefs.isProviderEnabled(freshItem.id) else { return }
        providerRevisions.advance(freshItem.id)
        if let idx = items.firstIndex(where: { $0.id == freshItem.id }) {
            items[idx] = freshItem
        } else {
            items.append(freshItem)
            reorderItemsInPlace()
        }
        let ts = Date()
        lastUpdated = ts
        Self.saveDiskCache(items: items, updatedAt: ts)
        onStatusChange?(mostUrgentItem)
        onLayoutChange?()
        if refreshOthers { Task { await refresh(force: true) } }
    }

    func connectCopilotViaGHCLI() {
        guard prefs.isProviderEnabled("copilot"), copilotConnectionTask == nil else { return }
        guard prefs.credential(for: "copilotToken").isEmpty else {
            openSettings(focusing: "copilot")
            return
        }
        let version = membershipVersions["copilot", default: 0]
        desktopConnectionStates["copilot"] = .checkingLocalLogin
        copilotConnectionTask = Task { @MainActor in
            defer {
                if membershipVersions["copilot", default: 0] == version {
                    copilotConnectionTask = nil
                    if desktopConnectionStates["copilot"]?.isBusy == true { desktopConnectionStates["copilot"] = nil }
                }
            }
            let tok = await environment.ghToken()
            guard !Task.isCancelled, prefs.isProviderEnabled("copilot"), membershipVersions["copilot", default: 0] == version,
                  prefs.credential(for: "copilotToken").isEmpty else { return }
            if let tok, !tok.isEmpty {
                desktopConnectionStates["copilot"] = nil
                prefs.setCredential(tok, for: "copilotToken", immediate: true)
                await refresh(force: true)
            } else {
                desktopConnectionStates["copilot"] = .failed("未找到本机 GitHub 登录，可直接填写 Token")
                if let index = items.firstIndex(where: { $0.id == "copilot" }), let desc = ProviderCatalog.byID["copilot"] {
                    items[index] = Self.makePlaceholder(for: desc, label: "未绑定", subText: "未找到本机 GitHub 登录，可直接填写 Token", actionKind: "configure_token")
                }
                openSettings(focusing: "copilot")
            }
        }
    }

    func performCardAction(_ item: QuotaItem) {
        guard prefs.isProviderEnabled(item.id), connectionState(for: item.id)?.isBusy != true else { return }
        if item.id == "gemini" { syncGemini(); return }
        if item.id == "claude" { connectClaude(); return }
        if item.isStale { Task { await refresh(force: true) }; return }
        if !item.isPending, case .failed = desktopConnectionStates[item.id], ["qoder", "qwenwork"].contains(item.id) {
            openProviderClient(item.id); return
        }
        if webLoginAttempts[item.id] != nil, let provider = ProviderCatalog.byID[item.id]?.webLoginProvider {
            presentWebLogin(for: provider); return
        }
        if let desc = ProviderCatalog.byID[item.id],
           let webProvider = desc.webLoginProvider,
           (item.actionKind?.hasPrefix("login_") == true || item.actionKind == "retry_login")
        {
            presentWebLogin(for: webProvider)
            return
        }

        switch item.actionKind {
        case "check_quota":
            return
        case "setup_agy":
            environment.openURL(AntigravityQuota.setupURL)
        case "connect_copilot":
            connectCopilotViaGHCLI()
        case "auth_desktop":
            authorizeDesktopKeychain(preferredID: item.id)
        case "open_app":
            openProviderClient(item.id)
        case "open_settings", "configure_token":
            openSettings(focusing: item.id)
        case "retry":
            Task { await refresh(force: true) }
        default:
            openAddAgentCatalog()
        }
    }

    private func setClaudePhase(_ state: DesktopConnectionState?, background: Bool, membership: UInt64? = nil) {
        if let membership, membershipVersions["claude", default: 0] != membership { return }
        if background { claudeRefreshState = state }
        else { desktopConnectionStates["claude"] = state }
    }

    func openExternalURL(_ url: URL) { environment.openURL(url) }

    func openProviderClient(_ id: String) {
        guard let url = environment.clientURL(id) else {
            desktopConnectionStates[id] = .failed("未找到客户端，请先安装并登录")
            return
        }
        if environment.openClient(url) { desktopConnectionStates[id] = nil }
        else { desktopConnectionStates[id] = .failed("客户端启动失败，请检查安装后重试") }
    }

    func canOpenProviderClient(_ id: String) -> Bool { environment.clientURL(id) != nil }

    func presentWebLogin(for provider: WebLoginProvider, switchAccount: Bool = false) {
        let id = provider == .deepseek ? "dsh" : provider.rawValue
        guard prefs.isProviderEnabled(id) else { return }
        let version = membershipVersions[id, default: 0]
        let attempt = UUID()
        webLoginAttempts[id] = attempt
        providerRevisions.advance(id)
        desktopConnectionStates[id] = .webLogin
        environment.webLogin(provider, switchAccount, { [weak self] state in
            guard let self, self.prefs.isProviderEnabled(id), self.membershipVersions[id, default: 0] == version,
                  self.webLoginAttempts[id] == attempt else { return }
            self.desktopConnectionStates[id] = state
            if let index = self.items.firstIndex(where: { $0.id == id }), self.items[index].isPending {
                if case .failed(let reason) = state {
                    self.items[index].subText = reason
                    self.items[index].actionKind = "retry_login"
                } else if state == nil, self.items[index].actionKind == "check_quota" {
                    self.items[index].actionKind = "login_\(provider.rawValue)"
                }
            }
            if state == nil { self.webLoginAttempts[id] = nil }
        }) { [weak self] fresh in
            guard let self, self.prefs.isProviderEnabled(id),
                  self.membershipVersions[id, default: 0] == version, self.webLoginAttempts[id] == attempt, fresh.id == id else { return }
            self.webLoginAttempts[id] = nil
            self.desktopConnectionStates[id] = nil
            self.applyInteractiveLoginResult(fresh)
        }
    }

    func cancelClaudeConnection() { claudeConnectionTask?.cancel() }

    func connectClaude() {
        guard prefs.isProviderEnabled("claude"), claudeConnectionTask == nil, claudeRefreshState == nil else { return }
        guard environment.findExecutable("claude") != nil else {
            desktopConnectionStates["claude"] = .failed("请先安装 Claude Code，安装并登录后再连接")
            environment.openURL(ClaudeCLIService.setupURL)
            return
        }
        providerRevisions.advance("claude")
        let version = membershipVersions["claude", default: 0]
        let previousBackground = claudeBackgroundTask
        let previousConnection = retiringClaudeConnectionTask
        desktopConnectionStates["claude"] = .checkingLogin
        claudeConnectionTask = Task {
            defer { if membershipVersions["claude", default: 0] == version { claudeConnectionTask = nil } }
            _ = await previousBackground?.value
            await previousConnection?.value
            guard !Task.isCancelled, membershipVersions["claude", default: 0] == version else { return }
            let outcome = await claudeService.fetch(interactive: true) { [weak self] state in
                await self?.setClaudePhase(state, background: false, membership: version)
            }
            guard membershipVersions["claude", default: 0] == version else { return }
            guard prefs.isProviderEnabled("claude") else {
                desktopConnectionStates["claude"] = nil
                return
            }
            providerRevisions.advance("claude")
            switch outcome {
            case .success(let fresh):
                desktopConnectionStates["claude"] = nil
                applyInteractiveLoginResult(fresh, refreshOthers: false)
            case .needsKeychainAuth(let reason), .unconfigured(let reason), .authExpired(let reason), .transientFailure(let reason):
                desktopConnectionStates["claude"] = .failed(reason)
                if let i = items.firstIndex(where: { $0.id == "claude" }), items[i].isPending,
                   let desc = ProviderCatalog.byID["claude"] {
                    items[i] = Self.makePlaceholder(for: desc, subText: reason, actionKind: "retry")
                }
            }
            holdPanelUntil = Date().addingTimeInterval(3.5)
            onEnsurePanelVisible?()
        }
    }

    func syncGemini() {
        guard prefs.isProviderEnabled("gemini"), !readingGemini else { return }
        let version = membershipVersions["gemini", default: 0]
        readingGemini = true
        providerRevisions.advance("gemini")
        desktopConnectionStates["gemini"] = .restoringConnection
        geminiSyncHint = "正在读取用量限额…"
        geminiSyncTask = Task {
            defer {
                if membershipVersions["gemini", default: 0] == version { readingGemini = false; geminiSyncTask = nil }
            }
            do {
                let item = try await geminiSyncController.sync { state in
                    guard membershipVersions["gemini", default: 0] == version else { return }
                    switch state {
                    case .waitingForPermission:
                        desktopConnectionStates["gemini"] = .accessibilityPermission
                        geminiSyncHint = "等待辅助功能授权；已开启但无效时，请移除旧条目并重新添加本应用"
                    case .reading:
                        desktopConnectionStates["gemini"] = .restoringConnection
                        geminiSyncHint = "正在读取用量限额…"
                    case .waitingForUsagePage:
                        desktopConnectionStates["gemini"] = .waitingForUsagePage
                        geminiSyncHint = "请打开 Gemini 设置 → 用量限额，打开后自动同步"
                        environment.openGemini()
                    }
                }
                guard prefs.isProviderEnabled("gemini"), membershipVersions["gemini", default: 0] == version else { return }
                geminiSyncHint = nil
                desktopConnectionStates["gemini"] = nil
                applyInteractiveLoginResult(item)
            } catch is CancellationError {
                if membershipVersions["gemini", default: 0] == version { geminiSyncHint = nil; desktopConnectionStates["gemini"] = nil }
            } catch {
                guard membershipVersions["gemini", default: 0] == version else { return }
                geminiSyncHint = (error as? GeminiDesktopQuota.ReadError)?.rawValue ?? "同步失败，请重试"
                desktopConnectionStates["gemini"] = .failed(geminiSyncHint ?? "同步失败，请重试")
                if let index = items.firstIndex(where: { $0.id == "gemini" }), items[index].isPending {
                    items[index].subText = geminiSyncHint
                    items[index].actionKind = "retry"
                }
            }
        }
    }

    func authorizeDesktopKeychain(preferredID: String) {
        guard prefs.isProviderEnabled(preferredID), ["qoder", "qwenwork"].contains(preferredID), !isPerformingModalAction,
              !["qoder", "qwenwork"].contains(where: { desktopConnectionStates[$0]?.isBusy == true }) else { return }
        providerRevisions.advance(preferredID)
        let version = membershipVersions[preferredID, default: 0]
        desktopConnectionStates[preferredID] = .authorizing
        isPerformingModalAction = true
        onReleaseKeyFocus?()

        Task {
            defer {
                if membershipVersions[preferredID, default: 0] == version {
                    isPerformingModalAction = false
                    if !prefs.isProviderEnabled(preferredID) { desktopConnectionStates[preferredID] = nil }
                }
            }
            let outcome = await desktopConnectionController.connect(preferredID) { state in
                guard membershipVersions[preferredID, default: 0] == version else { return }
                desktopConnectionStates[preferredID] = state
                if state == .loading {
                    isPerformingModalAction = false
                    holdPanelUntil = Date().addingTimeInterval(3.5)
                    onEnsurePanelVisible?()
                }
            }
            guard prefs.isProviderEnabled(preferredID), membershipVersions[preferredID, default: 0] == version,
                  let desc = ProviderCatalog.byID[preferredID] else { return }
            providerRevisions.advance(preferredID)
            holdPanelUntil = Date().addingTimeInterval(3.5)
            onEnsurePanelVisible?()
            switch outcome {
            case .success(let fresh):
                desktopConnectionStates[preferredID] = nil
                applyInteractiveLoginResult(fresh, refreshOthers: false)
            case .needsKeychainAuth(let reason), .unconfigured(let reason), .authExpired(let reason), .transientFailure(let reason):
                desktopConnectionStates[preferredID] = .failed(reason)
                if let idx = items.firstIndex(where: { $0.id == preferredID }) {
                    items[idx] = presentedItem(for: desc, outcome: outcome, previous: items[idx], credentials: prefs.credentials)
                }
                onStatusChange?(mostUrgentItem)
            }
        }
    }

    func moveItem(fromID: String, toID: String) {
        prefs.moveProvider(fromID: fromID, toID: toID)
    }

    func removeItemFromPanel(_ id: String) {
        membershipVersions[id, default: 0] &+= 1
        providerRevisions.advance(id)
        webLoginAttempts[id] = nil
        environment.cancelWebLogin(id)
        refreshingProviderIDs.remove(id)
        if id == "copilot" { copilotConnectionTask?.cancel(); copilotConnectionTask = nil }
        if id == "claude" {
            retiringClaudeConnectionTask = claudeConnectionTask
            cancelClaudeConnection()
            claudeConnectionTask = nil
            claudeBackgroundTask?.cancel()
            claudeRefreshState = nil
        }
        if id == "gemini" { geminiSyncTask?.cancel(); geminiSyncTask = nil; readingGemini = false; geminiSyncHint = nil }
        if desktopConnectionStates[id] == .authorizing { isPerformingModalAction = false }
        desktopConnectionStates[id] = nil
        holdPanelUntil = Date().addingTimeInterval(1.8)
        withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.85)) {
            items.removeAll { $0.id == id }
        }
        prefs.setProviderEnabled(id, false)
        onStatusChange?(mostUrgentItem)
        onLayoutChange?()
    }

    func addItemToPanel(_ id: String) {
        guard let desc = ProviderCatalog.byID[id] else { return }
        if !prefs.isProviderEnabled(id) { membershipVersions[id, default: 0] &+= 1 }
        prefs.setProviderEnabled(id, true)
        if !items.contains(where: { $0.id == id }) {
            items.append(Self.makePlaceholder(for: desc, subText: "等待读取额度", actionKind: Self.defaultActionKind(for: desc, outcome: nil)))
            reorderItemsInPlace()
        }
        onStatusChange?(mostUrgentItem)
        onLayoutChange?()
    }

    func reorderItemsInPlace() {
        let rank = Dictionary(
            prefs.normalizedProviderOrder.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { _, latest in latest }
        )
        withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.84)) {
            items.sort { (rank[$0.id] ?? 999) < (rank[$1.id] ?? 999) }
        }
        if let ts = lastUpdated {
            Self.saveDiskCache(items: items, updatedAt: ts)
        }
    }

    func restartRefreshTimer() {
        refreshTimer?.invalidate()
        let interval = TimeInterval(max(30, prefs.refreshIntervalSeconds))
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let strongSelf = self else { return }
            Task { @MainActor in
                guard !strongSelf.isSystemSleeping else { return }
                await strongSelf.refresh(force: false)
            }
        }
        t.tolerance = min(15, interval * 0.1)
        environment.scheduleTimer(t)
        refreshTimer = t
    }

    func setPanelVisible(_ visible: Bool) {
        clockTimer?.invalidate()
        clockTimer = nil
        guard visible else { return }
        self.now = Date()
        let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            guard let strongSelf = self else { return }
            Task { @MainActor in strongSelf.now = Date() }
        }
        t.tolerance = 3
        environment.scheduleTimer(t)
        clockTimer = t
    }

    private func setupSleepWakeLifecycle() {
        let nc = NSWorkspace.shared.notificationCenter
        let sleepObs = nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.isSystemSleeping = true }
        }
        let screenSleepObs = nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.isSystemSleeping = true }
        }
        let screenWakeObs = nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSystemSleeping = false
                self.now = Date()
            }
        }
        let wakeObs = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let strongSelf = self else { return }
            Task { @MainActor in
                strongSelf.isSystemSleeping = false
                strongSelf.now = Date()
                try? await strongSelf.environment.wakePause()
                await strongSelf.refresh(force: true)
            }
        }
        wakeObservers = [sleepObs, screenSleepObs, screenWakeObs, wakeObs]
    }

    var gridItems: [QuotaItem] { items.filter { $0.kind != "balance" } }
    var balanceItems: [QuotaItem] { items.filter { $0.kind == "balance" } }

    var mostUrgentItem: QuotaItem? {
        gridItems.filter { !$0.isPending }.min(by: { $0.remainingPercent < $1.remainingPercent })
    }

    func relativeUpdateText() -> String {
        if isRefreshing { return "同步中…" }
        guard let lastUpdated else { return items.isEmpty ? "" : "尚未同步" }
        let sec = max(0, Int(now.timeIntervalSince(lastUpdated)))
        if sec < 20 { return "刚刚更新" }
        if sec < 3600 { return "\(max(1, sec / 60))分钟前" }
        if sec < 86400 { return "\(sec / 3600)小时前" }
        return "\(sec / 86400)天前"
    }

    func refreshIfStale(maxAge: TimeInterval = 30) async {
        self.now = Date()
        if let lastUpdated, Date().timeIntervalSince(lastUpdated) < maxAge,
           Date().timeIntervalSince(lastRefreshAttemptAt) < maxAge
        {
            return
        }
        await refresh(force: false)
    }

    static func defaultActionKind(for desc: ProviderDescriptor, outcome: FetchOutcome?) -> String? {
        if case .claudeCLI = desc.authStyle { return "connect_claude" }
        if outcome == nil {
            switch desc.authStyle {
            case .webLogin, .hybridDSH, .hybridCopilot, .desktopKeychain, .apiKey:
                return "check_quota"
            default: break
            }
        }
        if let outcome {
            switch outcome {
            case .success: return nil
            case .needsKeychainAuth: return "auth_desktop"
            case .transientFailure: return "retry"
            case .unconfigured, .authExpired: break
            }
        }
        switch desc.authStyle {
        case .geminiDesktop:
            return "sync_gemini"
        case .claudeCLI: return "connect_claude"
        case .antigravityCLI:
            return "setup_agy"
        case .webLogin(let p):
            return "login_\(p.rawValue)"
        case .hybridDSH:
            return "login_deepseek"
        case .hybridCopilot:
            return PublicBalanceProviders.hasGHCLIInstalled ? "connect_copilot" : "open_settings"
        case .desktopKeychain:
            return outcome == nil ? "auth_desktop" : "open_app"
        case .apiKey:
            return "open_settings"
        }
    }

    private func acceptsCredentials(_ revisions: [String: Int], for desc: ProviderDescriptor) -> Bool {
        [desc.primarySecretKey, desc.secondarySecretKey].compactMap { $0 }.allSatisfy {
            prefs.credentialRevisions[$0, default: 0] == revisions[$0, default: 0]
        }
    }

    private func saveRefreshCookie(_ key: String, value: String, for desc: ProviderDescriptor, revisions: [String: Int], credentials: [String: Int]) {
        guard prefs.isProviderEnabled(desc.id), providerRevisions.accepts(revisions, for: desc.id),
              acceptsCredentials(credentials, for: desc), [desc.primarySecretKey, desc.secondarySecretKey].contains(key) else { return }
        prefs.updateRotatedCookieSilently(secretKey: key, newHeader: value)
    }

    func refresh(force: Bool) async {
        if isRefreshing {
            if force { needsFollowUpRefresh = true }
            return
        }
        isRefreshing = true
        lastRefreshAttemptAt = Date()

        let previousCount = items.count
        let refreshRevisions = providerRevisions.values
        let prevByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let orderedEnabled = prefs.normalizedProviderOrder.compactMap { id -> ProviderDescriptor? in
            guard prefs.isProviderEnabled(id) else { return nil }
            return ProviderCatalog.byID[id]
        }
        let credsSnapshot = prefs.credentials
        let credentialRevisions = prefs.credentialRevisions

        var outcomesByID: [String: FetchOutcome] = [:]
        await withTaskGroup(of: (String, FetchOutcome).self) { group in
            for desc in orderedEnabled {
                if webLoginAttempts[desc.id] != nil { continue }
                if desktopConnectionStates[desc.id]?.isBusy == true { continue }
                if desc.id == "gemini", prevByID["gemini"]?.geminiSyncedAt != nil { continue }
                desktopConnectionStates[desc.id] = nil
                if desc.id == "claude" {
                    claudeRefreshState = .checkingLogin
                    let service = claudeService
                    let version = membershipVersions["claude", default: 0]
                    let task = Task { [weak self] in
                        let model = self
                        return await service.fetch { state in
                            await model?.setClaudePhase(state, background: true, membership: version)
                        }
                    }
                    claudeBackgroundTask = task
                    group.addTask { [weak self] in
                        let model = self
                        let out = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
                        await model?.setClaudePhase(nil, background: true, membership: version)
                        return (desc.id, out)
                    }
                    continue
                }
                let fetch = environment.fetch
                refreshingProviderIDs.insert(desc.id)
                let model = self
                group.addTask {
                    let out = await PublicBalanceProviders.$saveRotatedCookie.withValue({ key, value in
                        await model.saveRefreshCookie(key, value: value, for: desc, revisions: refreshRevisions, credentials: credentialRevisions)
                    }) { await fetch(desc, credsSnapshot) }
                    return (desc.id, out)
                }
            }
            for await (id, outcome) in group {
                outcomesByID[id] = outcome
                refreshingProviderIDs.remove(id)
                // Publish each completed query, keeping membership and account changes authoritative.
                guard prefs.isProviderEnabled(id), providerRevisions.accepts(refreshRevisions, for: id),
                      desktopConnectionStates[id]?.isBusy != true,
                      let index = items.firstIndex(where: { $0.id == id }),
                      let desc = ProviderCatalog.byID[id], acceptsCredentials(credentialRevisions, for: desc) else { continue }
                items[index] = presentedItem(for: desc, outcome: outcome, previous: prevByID[id], credentials: credsSnapshot)
                onStatusChange?(mostUrgentItem)
            }
        }

        var anyFreshSuccess = false
        var next: [QuotaItem] = []

        for desc in orderedEnabled where prefs.isProviderEnabled(desc.id) {
            if !providerRevisions.accepts(refreshRevisions, for: desc.id)
                || !acceptsCredentials(credentialRevisions, for: desc)
                || webLoginAttempts[desc.id] != nil
                || desktopConnectionStates[desc.id]?.isBusy == true {
                if let current = items.first(where: { $0.id == desc.id }) { next.append(current) }
                continue
            }
            // A user can finish a manual sync while other providers are still refreshing.
            if desc.id == "gemini", let manual = items.first(where: { $0.id == "gemini" && $0.geminiSyncedAt != nil }) {
                next.append(manual)
                continue
            }
            guard let outcome = outcomesByID[desc.id] else {
                if let current = items.first(where: { $0.id == desc.id }) { next.append(current) }
                continue
            }
            if case .success = outcome {
                desktopConnectionStates[desc.id] = nil
                anyFreshSuccess = true
            }
            next.append(presentedItem(for: desc, outcome: outcome, previous: prevByID[desc.id], credentials: credsSnapshot))
        }

        let requestedIDs = Set(orderedEnabled.map(\.id))
        next.append(contentsOf: items.filter { !requestedIDs.contains($0.id) && prefs.isProviderEnabled($0.id) })
        let rank = Dictionary(prefs.normalizedProviderOrder.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
        next.sort { rank[$0.id, default: .max] < rank[$1.id, default: .max] }
        self.items = next
        if anyFreshSuccess || next.isEmpty {
            let ts = Date()
            self.lastUpdated = ts
            Self.saveDiskCache(items: next, updatedAt: ts)
        }
        self.now = Date()
        self.onStatusChange?(self.mostUrgentItem)
        if next.count != previousCount {
            self.onLayoutChange?()
        }

        isRefreshing = false
        if needsFollowUpRefresh {
            needsFollowUpRefresh = false
            await refresh(force: true)
        }
    }

    private func presentedItem(for desc: ProviderDescriptor, outcome: FetchOutcome, previous: QuotaItem?, credentials: [String: String]) -> QuotaItem {
        let result = Self.item(for: desc, outcome: outcome, previous: previous, credentials: credentials)
        if result.actionKind == "open_app", !canOpenProviderClient(desc.id) {
            return Self.makePlaceholder(for: desc, label: "未安装", subText: "请先安装并登录 \(desc.shortName) 客户端", actionKind: nil)
        }
        return result
    }

    private static func item(for desc: ProviderDescriptor, outcome: FetchOutcome, previous: QuotaItem?, credentials: [String: String]) -> QuotaItem {
        var action = defaultActionKind(for: desc, outcome: outcome)
        if case .authExpired = outcome {
            if desc.id == "dsh", !(credentials["deepseek"] ?? "").isEmpty { action = "open_settings" }
            if desc.id == "copilot", !(credentials["copilotToken"] ?? "").isEmpty { action = "configure_token" }
        }
        let name = desc.id == "dsh" ? ((credentials["deepseek"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "DSH" : "DeepSeek") : desc.shortName
        switch outcome {
        case .success(let fresh): return fresh
        case .transientFailure(let reason):
            if var previous, !previous.isPending {
                previous.isStale = true
                previous.subText = reason
                return previous
            }
            return makePlaceholder(for: desc, name: name, label: "周期", subText: reason, actionKind: action)
        case .needsKeychainAuth(let reason):
            return makePlaceholder(for: desc, name: name, label: "待授权", subText: reason, actionKind: action)
        case .authExpired(let reason):
            return makePlaceholder(for: desc, name: name, label: "过期", subText: reason, actionKind: action)
        case .unconfigured(let hint):
            return makePlaceholder(for: desc, name: name, label: "未绑定", subText: hint, actionKind: action)
        }
    }

    private static func makePlaceholder(
        for desc: ProviderDescriptor,
        name: String? = nil,
        label: String? = nil,
        subText: String?,
        actionKind: String?
    ) -> QuotaItem {
        QuotaItem(
            id: desc.id,
            name: name ?? desc.shortName,
            kind: desc.kind,
            windowLabel: label ?? (desc.kind == "balance" ? nil : desc.defaultWindowLabel),
            remainingPercent: -1,
            remainingText: "--",
            subText: subText,
            resetsAt: nil,
            status: "pending",
            isStale: false,
            actionKind: actionKind
        )
    }

    private static func loadDiskCache() -> PersistedSnapshotCache? {
        guard let data = try? Data(contentsOf: AppPreferences.snapshotCacheURL) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(PersistedSnapshotCache.self, from: data)
    }

    private static func saveDiskCache(items: [QuotaItem], updatedAt: Date) {
        let valid = items.filter { !$0.isPending || ($0.id == "gemini" && $0.geminiSyncedAt != nil) }
        let dir = AppPreferences.appConfigDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(PersistedSnapshotCache(updatedAt: updatedAt, items: valid)) {
            try? data.write(to: AppPreferences.snapshotCacheURL, options: [.atomic])
            chmod(AppPreferences.snapshotCacheURL.path, 0o600)
        }
    }

    static func mergeCachedWithPlaceholders(cached: [QuotaItem], placeholders: [QuotaItem]) -> [QuotaItem] {
        let byID = Dictionary(cached.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        return placeholders.map { placeholder in
            guard let cached = byID[placeholder.id] else { return placeholder }
            // Native Gemini snapshots cannot be revalidated by the automatic refresh.
            // Keep their history, but require a successful read in this session before
            // presenting a percentage as the current quota.
            if cached.id == "gemini", cached.geminiSyncedAt != nil {
                var pending = placeholder
                pending.geminiSyncedAt = cached.geminiSyncedAt
                pending.quotaDetails = cached.quotaDetails ?? cached.subText ?? cached.remainingText
                return pending
            }
            return cached
        }
    }

    static func buildPlaceholders(prefs: AppPreferences) -> [QuotaItem] {
        prefs.normalizedProviderOrder.compactMap { id in
            guard prefs.isProviderEnabled(id), let desc = ProviderCatalog.byID[id] else { return nil }
            return makePlaceholder(
                for: desc,
                subText: desc.id == "gemini" ? "待同步 · 打开用量限额页" : "同步中…",
                actionKind: defaultActionKind(for: desc, outcome: nil)
            )
        }
    }
}
