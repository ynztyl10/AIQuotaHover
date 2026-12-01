import AppKit
import SwiftUI

/// Inline Control-Center style configuration & 1-click Agent Gallery embedded inside the `336pt` Hover Panel.
/// Driven 100% by `ProviderCatalog` with zero per-provider switch duplication.
final class SettingsInteraction: ObservableObject {
    @Published var expandedKeyID: String?
}

struct InlineSettingsView: View {
    @ObservedObject var viewModel: QuotaViewModel
    @ObservedObject private var prefs: AppPreferences

    private let scanProvider: () -> LocalAppScanResult
    private let clipboard: () -> String?
    @StateObject private var interaction: SettingsInteraction
    init(viewModel: QuotaViewModel, scanProvider: @escaping () -> LocalAppScanResult = LocalAppScanResult.scan,
         interaction: SettingsInteraction? = nil,
         clipboard: @escaping () -> String? = { NSPasteboard.general.string(forType: .string) }) {
        let state = interaction ?? SettingsInteraction()
        if let focus = viewModel.focusedProviderID { state.expandedKeyID = ProviderCatalog.byID[focus]?.keyPlaceholder != nil ? focus : nil }
        self._interaction = StateObject(wrappedValue: state)
        self.clipboard = clipboard
        self.viewModel = viewModel
        self.prefs = viewModel.prefs
        self.scanProvider = scanProvider
        self._scan = State(initialValue: scanProvider())
    }
    @Environment(\.colorScheme) private var colorScheme
    @State private var scan: LocalAppScanResult


    private var cardBg: Color {
        colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.038)
    }

    private var cardStroke: Color {
        colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            headerBar

            if viewModel.settingsPage == "add" {
                addCatalogBody
            } else if let id = viewModel.focusedProviderID, let desc = ProviderCatalog.byID[id], prefs.isProviderEnabled(id) {
                providerSettingsBody(for: desc)
            } else {
                settingsBody
            }
        }
        .onAppear {
            scan = scanProvider()
            if let focus = viewModel.focusedProviderID {
                interaction.expandedKeyID = ProviderCatalog.byID[focus]?.keyPlaceholder != nil ? focus : nil
            }
        }
        .onChange(of: viewModel.focusedProviderID) { _, focus in
            interaction.expandedKeyID = focus.flatMap { ProviderCatalog.byID[$0]?.keyPlaceholder != nil ? $0 : nil }
            viewModel.onReleaseKeyFocus?()
            viewModel.onLayoutChange?()
        }
        .onDisappear {
            viewModel.onReleaseKeyFocus?()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            Button {
                viewModel.closeInlineSettings()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10.5, weight: .bold))
                    Text("返回看板")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(Color.accentColor)
                .padding(.vertical, 3)
                .padding(.trailing, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()
            Text(viewModel.settingsPage == "add" ? "添加应用" : (viewModel.focusedProviderID == nil ? "设置" : "账号与配置"))
                .font(.system(size: 11.5, weight: .semibold))
            Spacer()

            Button("完成") {
                viewModel.closeInlineSettings()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Add applications

    private var sortedCatalog: [ProviderDescriptor] {
        ProviderCatalog.all.sorted { a, b in
            let ia = scan.isInstalled(a.id)
            let ib = scan.isInstalled(b.id)
            if ia != ib { return ia && !ib }
            return false
        }
    }

    private var addCatalogBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("发现本机应用或点「+ 一键添加」，无需配置复杂参数")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 3)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 6) {
                    ForEach(sortedCatalog) { desc in
                        catalogCard(for: desc)
                    }
                }
                .padding(.trailing, 2)
            }
            .frame(height: 332)
        }
    }

    private func catalogCard(for desc: ProviderDescriptor) -> some View {
        let enabled = prefs.isProviderEnabled(desc.id)
        let installed = scan.isInstalled(desc.id)
        let ready = isReady(desc)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                BrandBadge(id: desc.id)

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 4) {
                        Text(desc.title)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)

                        if enabled || installed {
                            Text(enabled ? "已添加" : (desc.id == "dsh" && scan.hasDSHDesktopApp ? "桌面端已装" : "本机已装"))
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Color(red: 0.14, green: 0.76, blue: 0.50))
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule().fill(Color(red: 0.14, green: 0.76, blue: 0.50).opacity(0.15))
                                )
                        }
                    }

                    Text(viewModel.connectionState(for: desc.id)?.detail ?? ((item(for: desc.id)?.isPending == true || item(for: desc.id)?.isStale == true) ? item(for: desc.id)?.subText : nil) ?? (desc.id == "gemini" ? (viewModel.geminiSyncHint ?? desc.subtitle) : desc.subtitle))
                        .font(.system(size: 9.8))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)
                catalogTrailingAction(for: desc, enabled: enabled, ready: ready)
            }

            if interaction.expandedKeyID == desc.id {
                keyEditorBar(for: desc)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardBg))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(enabled ? Color.accentColor.opacity(0.28) : cardStroke, lineWidth: 0.8)
        )
    }

    @ViewBuilder
    private func catalogTrailingAction(for desc: ProviderDescriptor, enabled: Bool, ready: Bool) -> some View {
        if enabled, let state = viewModel.connectionState(for: desc.id), state.isBusy {
            HStack(spacing: 5) {
                DesktopConnectionProgress(state: state)
                removeButton(for: desc)
            }
        } else if !enabled {
            Button {
                handleOneClickAdd(desc)
            } label: {
                Text("+ 一键添加")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Capsule().fill(Color.accentColor))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("add-provider-\(desc.id)")
        } else if desktopClientMissing(desc) {
            HStack(spacing: 5) {
                Text("未安装").font(.system(size: 10.5)).foregroundStyle(.secondary)
                removeButton(for: desc)
            }
        } else if let live = item(for: desc.id), live.actionKind == "retry" || live.isStale {
            HStack(spacing: 5) {
                Button("重试") { viewModel.performCardAction(live) }
                    .buttonStyle(.bordered).controlSize(.mini)
                removeButton(for: desc)
            }
        } else if ready {
            HStack(spacing: 5) {
                if let live = item(for: desc.id), !live.isPending {
                    Text(live.remainingText)
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Color(red: 0.16, green: 0.78, blue: 0.50))
                } else {
                    Text("待查询")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }

                removeButton(for: desc)
            }
        } else {
            HStack(spacing: 4) {
                Button {
                    triggerQuickConnect(for: desc)
                } label: {
                    Text(quickConnectLabel(for: desc))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                }
                .buttonStyle(.plain)

                removeButton(for: desc)
            }
        }
    }

    private func quickConnectLabel(for desc: ProviderDescriptor) -> String {
        if let live = configurationAction(for: desc) { return live.actionButtonTitle ?? "重试" }
        if case .failed = viewModel.connectionState(for: desc.id) { return "重试" }
        switch desc.authStyle {
        case .claudeCLI: return "连接 Claude Code"
        case .geminiDesktop: return "从 Gemini 同步"
        case .antigravityCLI:
            return "接入说明"
        case .webLogin, .hybridDSH:
            return "立即登录"
        case .desktopKeychain:
            return scan.isInstalled(desc.id) ? "一键授权" : "未装客户端"
        case .hybridCopilot:
            return scan.hasGHCLI ? "一键连接" : "填入 Token"
        case .apiKey:
            return interaction.expandedKeyID == desc.id ? "收起" : "填入 Key"
        }
    }

    private func handleOneClickAdd(_ desc: ProviderDescriptor) {
        viewModel.addItemToPanel(desc.id)
        if case .claudeCLI = desc.authStyle { viewModel.connectClaude(); return }
        if case .geminiDesktop = desc.authStyle {
            viewModel.syncGemini()
            return
        }
        if desc.needsManualKeyOnAdd,
           let secretKey = desc.primarySecretKey,
           prefs.credential(for: secretKey).isEmpty
        {
            withAnimation(.easeInOut(duration: 0.18)) {
                interaction.expandedKeyID = desc.id
            }
        } else if desc.id == "copilot" && !scan.hasCopilotToken && scan.hasGHCLI && prefs.credential(for: desc.primarySecretKey).isEmpty {
            viewModel.connectCopilotViaGHCLI()
        }
    }

    private func triggerQuickConnect(for desc: ProviderDescriptor) {
        if let live = configurationAction(for: desc) { performConfigurationAction(live); return }
        if let webProvider = desc.webLoginProvider {
            viewModel.presentWebLogin(for: webProvider)
            return
        }
        switch desc.authStyle {
        case .claudeCLI:
            viewModel.connectClaude()
        case .geminiDesktop:
            viewModel.syncGemini()
        case .antigravityCLI:
            viewModel.openExternalURL(AntigravityQuota.setupURL)
        case .desktopKeychain:
            if scan.isInstalled(desc.id) {
                viewModel.authorizeDesktopKeychain(preferredID: desc.id)
            }
        case .hybridCopilot:
            if scan.hasGHCLI && prefs.credential(for: desc.primarySecretKey).isEmpty {
                viewModel.connectCopilotViaGHCLI()
            } else {
                toggleKeyEditor(for: desc.id)
            }
        case .apiKey:
            toggleKeyEditor(for: desc.id)
        default:
            break
        }
    }

    private func toggleKeyEditor(for id: String) {
        withAnimation(.easeInOut(duration: 0.18)) {
            interaction.expandedKeyID = (interaction.expandedKeyID == id) ? nil : id
            if interaction.expandedKeyID == nil { viewModel.onReleaseKeyFocus?() }
        }
        viewModel.onLayoutChange?()
    }

    // MARK: - Global preferences and individual account configuration

    private var settingsBody: some View {
        VStack(spacing: 12) {
            globalPreferencesCard
            Text("拖拽卡片调整顺序 · 右键卡片管理账号 · ⌘拖顶栏移动")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("退出应用") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.red.opacity(0.85))
            }
        }
    }

    private var globalPreferencesCard: some View {
        VStack(spacing: 6) {
            HStack {
                Text("状态栏显示最紧缺余量%")
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
                Toggle("", isOn: $prefs.showPercentInMenuBar)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }

            HStack {
                Text("自动刷新周期")
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
                Picker("", selection: $prefs.refreshIntervalSeconds) {
                    Text("1分").tag(60)
                    Text("2分").tag(120)
                    Text("5分").tag(300)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .frame(width: 118)
            }

            HStack {
                Text("登录系统自动启动")
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
                Toggle("", isOn: $prefs.launchAtLogin)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(cardBg))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(cardStroke, lineWidth: 0.8))
    }

    private func providerSettingsBody(for desc: ProviderDescriptor) -> some View {
        let ready = isReady(desc)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                BrandBadge(id: desc.id)
                    .scaleEffect(0.90)

                Text(desc.shortName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)

                if let state = viewModel.connectionState(for: desc.id), state.isBusy {
                    DesktopConnectionProgress(state: state)
                } else {
                    miniStatusPill(for: desc)
                }

                Spacer(minLength: 4)

                if let actTitle = providerActionTitle(for: desc, ready: ready) {
                    Button(actTitle) {
                        handleProviderAction(for: desc, ready: ready)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                removeButton(for: desc)
            }
            .frame(height: 31)

            Text(viewModel.connectionState(for: desc.id)?.detail ?? ((item(for: desc.id)?.isPending == true || item(for: desc.id)?.isStale == true) ? item(for: desc.id)?.subText : nil) ?? desc.subtitle)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 8)
            if interaction.expandedKeyID == desc.id, desc.keyPlaceholder != nil {
                keyEditorBar(for: desc)
                    .padding(.bottom, 5)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(cardBg))
        .help(viewModel.connectionState(for: desc.id)?.detail ?? desc.subtitle)
    }

    private func removeButton(for desc: ProviderDescriptor) -> some View {
        Button("移除") {
            if interaction.expandedKeyID == desc.id {
                interaction.expandedKeyID = nil
                if viewModel.focusedProviderID != desc.id { viewModel.onReleaseKeyFocus?() }
            }
            viewModel.removeItemFromPanel(desc.id)
            if viewModel.focusedProviderID == desc.id { viewModel.closeInlineSettings() }
        }
        .buttonStyle(.plain)
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(.secondary)
        .accessibilityLabel("移除\(desc.shortName)")
        .accessibilityIdentifier("remove-provider-\(desc.id)")
        .help("从看板移除，保留登录信息，可随时重新添加")
    }

    // MARK: - Inline Key Editor & Helpers

    private func keyEditorBar(for desc: ProviderDescriptor) -> some View {
        let secretKey = desc.primarySecretKey ?? desc.id
        let binding = Binding<String>(
            get: { prefs.credential(for: secretKey) },
            set: { prefs.setCredential($0, for: secretKey) }
        )

        return HStack(spacing: 5) {
            TextField(desc.keyPlaceholder ?? "粘贴 API Key", text: binding)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.system(size: 10.5, design: .monospaced))
                .simultaneousGesture(TapGesture().onEnded {
                    viewModel.onRequestKeyFocus?()
                })

            Button("粘贴") {
                if let clip = clipboard()?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !clip.isEmpty
                {
                    prefs.setCredential(clip, for: secretKey, immediate: true)
                    interaction.expandedKeyID = nil
                    viewModel.onReleaseKeyFocus?()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .help("零焦点直接读取剪贴板，完全不触碰输入法")

            if let portal = desc.keyPortalURL, let url = URL(string: portal) {
                Button("获取") {
                    viewModel.openExternalURL(url)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            Button("保存") {
                interaction.expandedKeyID = nil
                viewModel.onReleaseKeyFocus?()
                Task { await viewModel.refresh(force: true) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
    }

    private func item(for id: String) -> QuotaItem? {
        viewModel.items.first(where: { $0.id == id })
    }

    private func configurationAction(for desc: ProviderDescriptor) -> QuotaItem? {
        if desktopClientMissing(desc) { return nil }
        guard let live = item(for: desc.id), live.isPending,
              ["open_app", "auth_desktop", "open_settings", "configure_token"].contains(live.actionKind ?? "") else { return nil }
        return live
    }

    private func desktopClientMissing(_ desc: ProviderDescriptor) -> Bool {
        if case .desktopKeychain = desc.authStyle { return !scan.isInstalled(desc.id) || !viewModel.canOpenProviderClient(desc.id) }
        return false
    }

    private func performConfigurationAction(_ live: QuotaItem) {
        if ["open_settings", "configure_token"].contains(live.actionKind ?? "") {
            interaction.expandedKeyID = live.id
            viewModel.onLayoutChange?()
        } else { viewModel.performCardAction(live) }
    }

    private func isReady(_ desc: ProviderDescriptor) -> Bool {
        if let state = viewModel.connectionState(for: desc.id), case .failed = state { return false }
        if let live = item(for: desc.id), live.isPending,
           ["过期", "未绑定", "待授权"].contains(live.windowLabel ?? "") { return false }
        if let live = item(for: desc.id), !live.isPending { return true }
        let primaryVal = prefs.credential(for: desc.primarySecretKey)
        let secondaryVal = prefs.credential(for: desc.secondarySecretKey)

        switch desc.id {
        case "gemini":   return false
        case "chatgpt":  return scan.hasCodexAuth || !primaryVal.isEmpty
        case "claude":   return false
        case "copilot":  return scan.hasCopilotToken || !primaryVal.isEmpty
        case "dsh":      return scan.isInstalled("dsh") || !primaryVal.isEmpty || !secondaryVal.isEmpty
        case "qoder", "qwenwork":
            return false
        default:
            return !primaryVal.isEmpty
        }
    }

    private func providerActionTitle(for desc: ProviderDescriptor, ready: Bool) -> String? {
        if let state = viewModel.connectionState(for: desc.id), state.isBusy {
            return desc.id == "claude" && viewModel.claudeRefreshState == nil ? "取消" : nil
        }
        if desktopClientMissing(desc) { return nil }
        if let live = item(for: desc.id), live.actionKind == "retry" || live.isStale { return "重试" }
        if let live = configurationAction(for: desc) { return live.actionButtonTitle }
        if case .failed = viewModel.connectionState(for: desc.id) { return "重试" }
        switch desc.authStyle {
        case .claudeCLI: return ready ? "刷新" : "连接"
        case .geminiDesktop: return "同步"
        case .antigravityCLI:
            return "接入说明"
        case .webLogin:
            return ready ? "换号" : "登录"
        case .hybridDSH:
            return ready ? "Key" : "登录"
        case .desktopKeychain:
            if ready { return "打开客户端" }
            return scan.isInstalled(desc.id) ? "授权" : nil
        case .hybridCopilot:
            if ready { return "Token" }
            return scan.hasGHCLI ? "连接" : "Token"
        case .apiKey:
            return interaction.expandedKeyID == desc.id ? "收起" : "Key"
        }
    }

    private func handleProviderAction(for desc: ProviderDescriptor, ready: Bool) {
        if let live = item(for: desc.id), live.actionKind == "retry" || live.isStale { viewModel.performCardAction(live); return }
        if desc.id == "claude", viewModel.connectionState(for: desc.id)?.isBusy == true {
            viewModel.cancelClaudeConnection(); return
        }
        if let live = configurationAction(for: desc) { performConfigurationAction(live); return }
        switch desc.authStyle {
        case .claudeCLI:
            viewModel.connectClaude()
        case .geminiDesktop:
            viewModel.syncGemini()
        case .antigravityCLI:
            viewModel.openExternalURL(AntigravityQuota.setupURL)
        case .webLogin(let webProvider):
            viewModel.presentWebLogin(for: webProvider, switchAccount: ready)
        case .hybridDSH:
            if ready {
                toggleKeyEditor(for: desc.id)
            } else {
                viewModel.presentWebLogin(for: .deepseek)
            }
        case .desktopKeychain:
            if ready { viewModel.openProviderClient(desc.id) }
            else { viewModel.authorizeDesktopKeychain(preferredID: desc.id) }
        case .hybridCopilot:
            if !ready && scan.hasGHCLI && prefs.credential(for: desc.primarySecretKey).isEmpty {
                viewModel.connectCopilotViaGHCLI()
            } else {
                toggleKeyEditor(for: desc.id)
            }
        case .apiKey:
            toggleKeyEditor(for: desc.id)
        }
    }

    private func pendingStatus(for desc: ProviderDescriptor) -> String {
        if desktopClientMissing(desc) { return "未安装" }
        if let item = item(for: desc.id), item.actionKind == "retry" || item.isStale { return "读取失败" }
        if let state = viewModel.connectionState(for: desc.id), case .failed = state { return "连接失败" }
        let label = item(for: desc.id)?.windowLabel
        if label == "过期" {
            return ["open_settings", "configure_token"].contains(item(for: desc.id)?.actionKind ?? "") ? "凭据失效" : "登录过期"
        }
        if label == "待授权" { return "待授权" }
        switch desc.authStyle {
        case .geminiDesktop: return "待同步"
        case .desktopKeychain: return scan.isInstalled(desc.id) ? "待授权" : "未安装"
        case .antigravityCLI: return "待接入"
        case .claudeCLI, .webLogin, .hybridDSH: return isReady(desc) ? "待查询" : "待登录"
        case .apiKey, .hybridCopilot: return isReady(desc) ? "待查询" : "待配置"
        }
    }

    @ViewBuilder
    private func miniStatusPill(for desc: ProviderDescriptor) -> some View {
        let item = item(for: desc.id)
        if let item, !item.isPending, !item.isStale, viewModel.connectionState(for: desc.id) == nil {
            Text(item.remainingText)
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color(red: 0.14, green: 0.76, blue: 0.50))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color(red: 0.14, green: 0.76, blue: 0.50).opacity(0.14)))
        } else {
            Text(pendingStatus(for: desc))
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.secondary.opacity(0.12)))
        }
    }
}
