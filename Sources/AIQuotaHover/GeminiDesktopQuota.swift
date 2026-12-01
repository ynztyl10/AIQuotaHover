import AppKit
import ApplicationServices

enum GeminiDesktopQuota {
    static let usagePage = URL(string: "https://gemini.google.com/usage")!
    static let bundleID = "com.google.GeminiMacOS"

    enum ReadError: String, Error {
        case permissionRequired = "当前版本未获辅助功能授权；若开关已开启，请移除旧条目并重新添加 AIQuotaHover"
        case openApp = "请打开 Gemini 客户端"
        case openLimits = "请打开 Gemini 设置 → 用量限额"
        case unavailable = "未读到完整用量，请在 Gemini 中重新载入后再同步"
    }

    private struct Window {
        var label: String
        var used: Int?
        var reset: String?
    }

    static func parse(_ labels: [String], at date: Date) throws -> QuotaItem {
        var windows: [Window] = []
        for label in labels {
            let text = label.trimmingCharacters(in: .whitespacesAndNewlines)
            let kind: String?
            switch text.lowercased() {
            case "当前用量", "目前用量", "目前使用量", "当前使用量", "current usage", "five-hour limit", "5-hour limit": kind = "5h"
            case "每周限额", "每週限額", "每週上限", "每周用量", "weekly usage", "weekly limit": kind = "周"
            default: kind = nil
            }
            if let kind {
                if windows.last?.label != kind { windows.append(Window(label: kind)) }
                continue
            }
            guard let i = windows.indices.last else { continue }
            if text.range(of: #"^(?:已使用\s*\d{1,3}\s*[%％]|\d{1,3}\s*[%％]\s*used)$"#, options: [.regularExpression, .caseInsensitive]) != nil,
               let value = Int(text.filter(\.isNumber)) {
                guard value <= 100, windows[i].used == nil || windows[i].used == value else { throw ReadError.unavailable }
                windows[i].used = value
            } else if text.range(of: #"^(重置|重設|重設時間|resets?\b)"#, options: [.regularExpression, .caseInsensitive]) != nil {
                // Some Chinese AX labels join the day and time, e.g. “12月 418:31”.
                windows[i].reset = text.replacingOccurrences(of: #"(\d{1,2})月\s*([1-9])([01]\d|2[0-3]):(\d{2})$"#,
                    with: "$1月$2日 $3:$4", options: .regularExpression)
            }
        }
        guard !windows.isEmpty, Set(windows.map(\.label)).count == windows.count,
              windows.allSatisfy({ $0.used != nil }),
              let limiting = windows.max(by: { ($0.used ?? 0) < ($1.used ?? 0) }), let used = limiting.used else {
            throw ReadError.unavailable
        }
        let summary = windows.compactMap { w in w.used.map { "\(w.label) \(100 - $0)%" } }
        let details = zip(summary, windows).map { value, window in
            window.reset.map { value + " · " + $0 } ?? value
        }
        return QuotaItem(id: "gemini", name: "Gemini", kind: "quota", windowLabel: limiting.label,
                         remainingPercent: Double(100 - used), remainingText: "\(100 - used)%",
                         subText: summary.joined(separator: " · "), resetsAt: nil,
                         status: HoverDataFetcher.statusFor(Double(100 - used)), actionKind: "sync_gemini",
                         quotaDetails: details.joined(separator: "\n"), geminiSyncedAt: date)
    }

    struct Accessibility {
        var isTrusted: () -> Bool = { AXIsProcessTrusted() }
        var application: () -> AXUIElement? = {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.35)
            return root
        }
        var attribute: (AXUIElement, String) -> CFTypeRef? = { item, key in
            var result: CFTypeRef?
            return AXUIElementCopyAttributeValue(item, key as CFString, &result) == .success ? result : nil
        }
        var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    }

    static func read(accessibility: Accessibility = Accessibility()) throws -> QuotaItem {
        guard accessibility.isTrusted() else { throw ReadError.permissionRequired }
        guard let root = accessibility.application() else { throw ReadError.openApp }
        let attribute = accessibility.attribute
        let windows = attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let titles = ["settings", "preferences", "usage limits", "设置", "設定", "偏好设置", "偏好設定", "用量限额", "使用限额", "用量限制", "用量限額"]
        let settings = windows.filter {
            guard let title = (attribute($0, kAXTitleAttribute) as? String)?.lowercased() else { return false }
            return titles.contains(title) || titles.contains { title == "gemini – " + $0 || title == "gemini - " + $0 }
        }
        guard !settings.isEmpty else { throw ReadError.openLimits }
        let deadline = accessibility.uptime() + 5
        for window in settings {
            var labels: [String] = []
            var visited = 0
            func walk(_ element: AXUIElement, depth: Int) throws {
                guard visited < 1000, depth < 40, accessibility.uptime() < deadline else { throw ReadError.unavailable }
                visited += 1
                let role = attribute(element, kAXRoleAttribute) as? String
                if role == kAXTextFieldRole || role == kAXTextAreaRole || role == "AXSecureTextField" { return }
                if role == kAXStaticTextRole || role == "AXHeading" {
                    var seen = Set<String>()
                    for key in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                        if let text = attribute(element, key) as? String, text.count <= 200, seen.insert(text).inserted {
                            labels.append(text)
                        }
                    }
                    return
                }
                for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                    try walk(child, depth: depth + 1)
                }
            }
            try walk(window, depth: 0)
            if let result = try? parse(labels, at: Date()) { return result }
        }
        throw ReadError.unavailable
    }
}
