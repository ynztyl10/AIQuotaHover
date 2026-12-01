import Foundation
import QuotaAdapters

enum DesktopConnectionState: Equatable {
    case restoringConnection
    case checkingLocalLogin
    case webLogin
    case accessibilityPermission
    case waitingForUsagePage
    case checkingLogin
    case browserLogin
    case authorizing
    case loading
    case failed(String)

    var isBusy: Bool {
        if case .failed = self { return false }; return true
    }
    var title: String {
        switch self {
        case .restoringConnection: return "读取额度…"
        case .checkingLocalLogin: return "检查登录…"
        case .webLogin: return "等待登录…"
        case .accessibilityPermission: return "等待授权…"
        case .waitingForUsagePage: return "等待用量页…"
        case .checkingLogin: return "检查登录…"
        case .browserLogin: return "等待登录…"
        case .authorizing: return "等待授权…"
        case .loading: return "读取额度…"
        case .failed: return "重试连接"
        }
    }
    var detail: String {
        switch self {
        case .restoringConnection: return "正在检查已有登录或配置并查询额度"
        case .checkingLocalLogin: return "正在读取本机已有登录"
        case .webLogin: return "请在登录窗口完成登录，成功后自动读取额度"
        case .accessibilityPermission: return "请在系统辅助功能中允许本应用"
        case .waitingForUsagePage: return "请打开 Gemini 设置 → 用量限额，打开后自动同步"
        case .checkingLogin: return "正在检查 Claude Code 登录状态"
        case .browserLogin: return "在浏览器登录后，确认 Authorize / 授权给 Claude Code"
        case .authorizing: return "请确认系统钥匙串提示"
        case .loading: return "已授权 · 正在查询额度"
        case .failed(let message): return message
        }
    }
}

@MainActor
struct DesktopConnectionController {
    var authorize: (String) async -> String = { id in
        await Task.detached(priority: .userInitiated) {
            switch id {
            case "qoder": return QoderAdapter.checkStatus(interactive: true).state
            case "qwenwork": return QwenWorkAdapter.checkStatus(interactive: true).state
            default: return "unsupported"
            }
        }.value
    }
    var fetch: (String) async -> FetchOutcome = { id in
        switch id {
        case "qoder": return await HoverDataFetcher.fetchQoder()
        case "qwenwork": return await HoverDataFetcher.fetchQwenWork()
        default: return .unconfigured("不支持的客户端")
        }
    }

    func connect(_ id: String, onState: (DesktopConnectionState) -> Void) async -> FetchOutcome {
        onState(.authorizing)
        switch await authorize(id) {
        case "available":
            onState(.loading)
            return await fetch(id)
        case "cancelled": return .needsKeychainAuth("已取消授权，点击可重试")
        case "needs_authorization": return .needsKeychainAuth("尚未获准访问，请重试授权")
        case "missing": return .unconfigured("未找到登录态，请先打开客户端登录")
        case "invalid": return .authExpired("登录态无效，请在客户端重新登录")
        default: return .transientFailure("读取登录态失败，请重试")
        }
    }
}

/// Prevent a background request started before an interactive update from replacing it.
struct ProviderUpdateRevisions {
    private(set) var values: [String: Int] = [:]
    mutating func advance(_ id: String) { values[id, default: 0] += 1 }
    func accepts(_ snapshot: [String: Int], for id: String) -> Bool {
        values[id, default: 0] == snapshot[id, default: 0]
    }
}
