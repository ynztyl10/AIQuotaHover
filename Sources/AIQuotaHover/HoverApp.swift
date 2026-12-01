import AppKit
import QuotaAdapters
import QuartzCore
import SwiftUI

/// Custom `NSHostingView` subclass that suppresses AppKit's automatic `NSTextInputClient` / `TSMDocument`
/// registration unless an explicit text field is being edited (`allowsTextInput == true`).
/// Without this override, `NSHostingView` creates a Roman/non-editable `NSTextInputContext` on mouse/button
/// interactions, which can cause macOS `HIToolbox` to flip non-Roman Input Methods (Pinyin/Sogou/Rime/WeChat/etc.) to `ABC`.
final class SilentHostingView<Content: View>: NSHostingView<Content> {
    var allowsTextInput: Bool = false

    override var inputContext: NSTextInputContext? {
        allowsTextInput ? super.inputContext : nil
    }

    override var acceptsFirstResponder: Bool {
        allowsTextInput
    }
}

class FloatingHoverPanel: NSPanel {
    var allowsKeyStatus: Bool = false

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isFloatingPanel = true
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.hidesOnDeactivate = false
        self.isMovableByWindowBackground = false
        self.becomesKeyOnlyIfNeeded = true
        self.ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool { allowsKeyStatus }
    override var canBecomeMain: Bool { false }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        guard responder == nil || allowsKeyStatus else { return false }
        return super.makeFirstResponder(responder)
    }

    /// Order the nonactivating panel out so AppKit releases its keyboard focus.
    /// Calling resignKey directly only invokes a lifecycle notification.
    func endTextEditing(preservingVisibility: Bool, clearInputContext: () -> Void) {
        guard allowsKeyStatus || isKeyWindow else { return }
        let restoreVisibility = preservingVisibility && isVisible
        _ = makeFirstResponder(nil)
        orderOut(nil)
        clearInputContext()
        allowsKeyStatus = false
        if restoreVisibility { orderFrontRegardless() }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if allowsKeyStatus, event.type == .keyDown {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
                switch chars {
                case "v": if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return true }
                case "c": if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) { return true }
                case "x": if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) { return true }
                case "a": if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self) { return true }
                default: break
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class ButtonHoverResponder: NSResponder {
    var onEntered: (() -> Void)?
    var onExited: (() -> Void)?

    override func mouseEntered(with event: NSEvent) { onEntered?() }
    override func mouseExited(with event: NSEvent) { onExited?() }
}

@MainActor
final class HoverStatusBarController: NSObject {
    private static let autosaveKey = "AIQuotaHoverStatusItem"
    private static let preferredPosDefaultsKey = "NSStatusItem Preferred Position AIQuotaHoverStatusItem"

    private let statusItem: NSStatusItem
    private let panel: FloatingHoverPanel
    private var hostingView: SilentHostingView<QuotaPanelView>?
    private let viewModel: QuotaViewModel
    private let hoverResponder = ButtonHoverResponder()
    private var trackingArea: NSTrackingArea?

    private var showWorkItem: DispatchWorkItem?
    private var hideGeneration: UInt64 = 0
    private var isClosing: Bool = false
    private var dismissCheckTimer: Timer?
    private var outsideSince: Date?
    private var globalClickMonitor: Any?
    private var spaceChangeObserver: NSObjectProtocol?
    private var appActivationObserver: NSObjectProtocol?

    private var shouldHoldPanelOpen: Bool {
        viewModel.isPinned
            || viewModel.isShowingSettings
            || viewModel.isPerformingModalAction
            || Date() < viewModel.holdPanelUntil
    }

    struct Environment {
        var mouse: @MainActor () -> NSPoint = { NSEvent.mouseLocation }
        var modifiers: @MainActor () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
        var pressedButtons: @MainActor () -> Int = { NSEvent.pressedMouseButtons }
        var currentEvent: @MainActor () -> NSEvent? = { NSApp.currentEvent }
        var windowInfo: @MainActor () -> [[String: Any]]? = { CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] }
        var buttonFrame: @MainActor (NSStatusBarButton?) -> NSRect? = { button in
            guard let button, let win = button.window, button.bounds.width > 1 else { return nil }
            let rect = win.convertToScreen(button.convert(button.bounds, to: nil))
            return rect.width > 1 ? rect : nil
        }
        var addClickMonitor: @MainActor (@escaping (NSEvent) -> Void) -> Any? = { NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: $0) }
        var removeClickMonitor: @MainActor (Any) -> Void = { NSEvent.removeMonitor($0) }
        var showMenu: @MainActor (NSMenu, NSStatusBarButton) -> Void = { $0.popUp(positioning: nil, at: NSPoint(x: 0, y: $1.bounds.height + 4), in: $1) }
        var terminate: @MainActor () -> Void = { NSApplication.shared.terminate(nil) }
    }
    private let environment: Environment

    init(viewModel: QuotaViewModel? = nil, panel: FloatingHoverPanel? = nil,
         statusItem: NSStatusItem? = nil, defaults: UserDefaults = QuotaEnvironment.defaults,
         environment: Environment = Environment()) {
        self.environment = environment
        if defaults.object(forKey: Self.preferredPosDefaultsKey) == nil {
            defaults.set(258.0, forKey: Self.preferredPosDefaultsKey)
        }

        let item = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if statusItem == nil { item.autosaveName = Self.autosaveKey }
        self.statusItem = item
        self.viewModel = viewModel ?? QuotaViewModel()
        self.panel = panel ?? FloatingHoverPanel(contentRect: NSRect(x: 0, y: 0, width: 336, height: 318))
        super.init()

        setupPanel()
        setupStatusItem()
        setupGlobalMonitors()

        self.viewModel.onStatusChange = { [weak self] urgent in
            self?.updateStatusButtonAppearance(urgentItem: urgent)
        }
        self.viewModel.onLayoutChange = { [weak self] in
            self?.relayoutPanelIfVisible()
        }
        self.viewModel.onRequestKeyFocus = { [weak self] in
            guard let self else { return }
            self.hostingView?.allowsTextInput = true
            self.panel.allowsKeyStatus = true
            self.panel.makeKey()
        }
        self.viewModel.onReleaseKeyFocus = { [weak self] in
            self?.releaseKeyFocusIfNeeded()
        }
        self.viewModel.onEnsurePanelVisible = { [weak self] in
            guard let self else { return }
            if !self.panel.isVisible || self.isClosing {
                self.showPanel()
            } else {
                self.ensureDismissMonitorRunning()
                self.installOutsideClickMonitorIfNeeded()
            }
        }
        self.viewModel.onExitInlineSettings = { [weak self] in
            guard let self else { return }
            self.outsideSince = nil
            self.ensureDismissMonitorRunning()
            self.installOutsideClickMonitorIfNeeded()
        }
        updateStatusButtonAppearance(urgentItem: self.viewModel.mostUrgentItem)
    }

    func stop() {
        releaseKeyFocusIfNeeded(preservingVisibility: false)
        showWorkItem?.cancel()
        stopDismissMonitor()
        removeOutsideClickMonitor()
        if let obs = spaceChangeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            spaceChangeObserver = nil
        }
        if let obs = appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            appActivationObserver = nil
        }
        if let area = trackingArea, let button = statusItem.button {
            button.removeTrackingArea(area)
            trackingArea = nil
        }
        viewModel.stop()
    }

    private func releaseKeyFocusIfNeeded(preservingVisibility: Bool = true) {
        panel.endTextEditing(preservingVisibility: preservingVisibility) {
            hostingView?.allowsTextInput = false
        }
    }

    private func setupPanel() {
        let rootView = QuotaPanelView(
            viewModel: viewModel,
            onTogglePin: { [weak self] in self?.togglePin() }
        )
        let hosting = SilentHostingView(rootView: rootView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        self.hostingView = hosting
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
    }

    private func setupStatusItem() {
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        hoverResponder.onEntered = { [weak self] in self?.scheduleHoverOpen() }
        hoverResponder.onExited = { [weak self] in self?.showWorkItem?.cancel() }

        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: hoverResponder,
            userInfo: nil
        )
        button.addTrackingArea(area)
        trackingArea = area
    }

    private func setupGlobalMonitors() {
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated { self?.releaseKeyFocusIfNeeded() }
        }
        spaceChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let strongSelf = self else { return }
            Task { @MainActor in
                if !strongSelf.viewModel.isPinned {
                    strongSelf.forceHideImmediately()
                }
            }
        }
    }

    private func installOutsideClickMonitorIfNeeded() {
        guard globalClickMonitor == nil else { return }
        globalClickMonitor = environment.addClickMonitor { [weak self] _ in
            guard let strongSelf = self else { return }
            Task { @MainActor in
                guard strongSelf.panel.isVisible else { return }
                let mouse = strongSelf.environment.mouse()
                let inPanel = strongSelf.panel.frame.contains(mouse)
                let inButton = strongSelf.statusButtonScreenFrame()?.contains(mouse) ?? false
                if !inPanel && !inButton {
                    // A pinned panel may stay visible, but it must not keep editing
                    // after the user clicks back into Calendar or another app.
                    strongSelf.releaseKeyFocusIfNeeded()
                    guard !strongSelf.viewModel.isPinned,
                          !strongSelf.viewModel.isPerformingModalAction else { return }
                    strongSelf.viewModel.isShowingSettings = false
                    strongSelf.viewModel.holdPanelUntil = .distantPast
                    strongSelf.forceHideImmediately()
                }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = globalClickMonitor {
            environment.removeClickMonitor(monitor)
            globalClickMonitor = nil
        }
    }

    @objc func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = environment.currentEvent() else { return }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu()
        } else if !panel.isVisible || isClosing {
            showPanel()
        } else {
            viewModel.isPinned = false
            viewModel.isShowingSettings = false
            viewModel.holdPanelUntil = .distantPast
            forceHideImmediately()
        }
    }

    private func updateStatusButtonAppearance(urgentItem: QuotaItem?) {
        guard let button = statusItem.button else { return }

        if let sym = NSImage(systemSymbolName: "chart.bar.fill", accessibilityDescription: "AI 额度") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
            let img = sym.withSymbolConfiguration(cfg)
            img?.isTemplate = true
            button.image = img
        }

        if viewModel.prefs.showPercentInMenuBar, let item = urgentItem {
            let pctStr = " \(Int(item.remainingPercent.rounded()))%"
            button.attributedTitle = NSAttributedString(
                string: pctStr,
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
                    .foregroundColor: item.status == "critical"
                        ? NSColor.systemRed
                        : (item.status == "warning" ? NSColor.systemOrange : NSColor.labelColor)
                ]
            )
        } else {
            button.title = ""
        }
    }

    func scheduleHoverOpen() {
        if environment.modifiers().contains(.command) || environment.pressedButtons() != 0 {
            return
        }
        if panel.isVisible && !isClosing {
            outsideSince = nil
            ensureDismissMonitorRunning()
            return
        }

        showWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self,
                      let btnFrame = self.statusButtonScreenFrame(),
                      btnFrame.contains(self.environment.mouse()),
                      !self.environment.modifiers().contains(.command),
                      self.environment.pressedButtons() == 0,
                      !self.hasCompetingPopupOrNotification(near: btnFrame)
                else { return }
                self.showPanel()
            }
        }
        showWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
    }

    private func statusButtonScreenFrame() -> NSRect? {
        environment.buttonFrame(statusItem.button)
    }

    private func resolveScreenAndVisibleFrame(for btnFrame: NSRect) -> (screen: NSScreen?, visibleFrame: NSRect) {
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(btnFrame) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        return (screen, visible)
    }

    private func relayoutPanelIfVisible() {
        guard panel.isVisible, !isClosing, let hosting = panel.contentView else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible, !self.isClosing else { return }
            let fit = hosting.fittingSize
            guard fit.width > 0 && fit.height > 0 else { return }
            if let btnFrame = self.statusButtonScreenFrame() {
                let (_, visibleFrame) = self.resolveScreenAndVisibleFrame(for: btnFrame)
                let x = max(visibleFrame.minX + 8, min(btnFrame.midX - fit.width / 2.0, visibleFrame.maxX - fit.width - 8))
                let y = max(visibleFrame.minY + 8, btnFrame.minY - fit.height - 6)
                self.panel.setFrame(NSRect(x: x, y: y, width: fit.width, height: fit.height), display: true, animate: true)
            } else {
                self.panel.setContentSize(fit)
            }
        }
    }

    /// Dynamically inspects screen geometry (`NSScreen.frame.maxY - visibleFrame.maxY`) and CoreGraphics
    /// window metadata so we never overlap an open menu/popover or top-right Notification Center banner.
    func hasCompetingPopupOrNotification(near btnFrame: NSRect) -> Bool {
        guard let infoList = environment.windowInfo() else {
            return false
        }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let primaryScreen = NSScreen.screens.first
        let primaryHeight = primaryScreen?.frame.height ?? 900
        let (activeScreen, _) = resolveScreenAndVisibleFrame(for: btnFrame)
        let menuBarHeight = max(24.0, (activeScreen.map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 28.0) + 4.0)

        let watchZone = NSRect(
            x: btnFrame.midX - 180,
            y: btnFrame.minY - 340,
            width: 360,
            height: 340
        )

        for info in infoList {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != myPID,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer >= 1 && layer < 1000,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary
            else { continue }

            var cgRect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &cgRect) else { continue }
            if cgRect.maxY <= menuBarHeight || cgRect.height <= 36 { continue }
            if let screenWidth = activeScreen?.frame.width, cgRect.width >= screenWidth * 0.85 { continue }

            let appKitRect = NSRect(
                x: cgRect.origin.x,
                y: primaryHeight - cgRect.origin.y - cgRect.height,
                width: cgRect.width,
                height: cgRect.height
            )
            if appKitRect.intersects(watchZone) {
                return true
            }
        }
        return false
    }

    func showPanel() {
        guard let btnFrame = statusButtonScreenFrame() else { return }
        showWorkItem?.cancel()
        hideGeneration &+= 1
        isClosing = false
        outsideSince = nil
        panel.ignoresMouseEvents = false

        if let hosting = panel.contentView {
            let fit = hosting.fittingSize
            if fit.width > 0 && fit.height > 0 {
                panel.setContentSize(fit)
            }
        }

        let panelSize = panel.frame.size
        let (_, visibleFrame) = resolveScreenAndVisibleFrame(for: btnFrame)
        let x = max(visibleFrame.minX + 8, min(btnFrame.midX - panelSize.width / 2.0, visibleFrame.maxX - panelSize.width - 8))
        let targetY = max(visibleFrame.minY + 8, btnFrame.minY - panelSize.height - 6)

        if !panel.isVisible {
            panel.alphaValue = 0
            panel.setFrameOrigin(NSPoint(x: x, y: targetY + 4))
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.13
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1.0
            panel.animator().setFrameOrigin(NSPoint(x: x, y: targetY))
        }

        ensureDismissMonitorRunning()
        installOutsideClickMonitorIfNeeded()
        viewModel.setPanelVisible(true)
        Task { await viewModel.refreshIfStale(maxAge: 30) }
    }

    func hidePanelAnimated() {
        guard panel.isVisible, !isClosing else { return }
        isClosing = true
        panel.ignoresMouseEvents = true
        releaseKeyFocusIfNeeded(preservingVisibility: false)
        hideGeneration &+= 1
        let expectedGen = hideGeneration

        let endOrigin = NSPoint(x: panel.frame.origin.x, y: panel.frame.origin.y + 3)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.13
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0.0
            panel.animator().setFrameOrigin(endOrigin)
        }, completionHandler: { [weak self] in
            guard let strongSelf = self else { return }
            Task { @MainActor in
                guard strongSelf.hideGeneration == expectedGen, strongSelf.isClosing else { return }
                strongSelf.forceHideImmediately()
            }
        })

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let strongSelf = self, strongSelf.hideGeneration == expectedGen, strongSelf.isClosing else { return }
            strongSelf.forceHideImmediately()
        }
    }

    func forceHideImmediately() {
        showWorkItem?.cancel()
        isClosing = false
        outsideSince = nil
        panel.ignoresMouseEvents = true
        releaseKeyFocusIfNeeded(preservingVisibility: false)
        removeOutsideClickMonitor()
        viewModel.setPanelVisible(false)
        panel.alphaValue = 0
        panel.orderOut(nil)
        stopDismissMonitor()
    }

    func togglePin() {
        viewModel.isPinned.toggle()
        if !viewModel.isPinned {
            outsideSince = nil
            ensureDismissMonitorRunning()
            installOutsideClickMonitorIfNeeded()
        }
    }

    private func ensureDismissMonitorRunning() {
        guard dismissCheckTimer == nil else { return }
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            guard let strongSelf = self else { return }
            Task { @MainActor in strongSelf.evaluateMouseHoverZone() }
        }
        RunLoop.main.add(timer, forMode: .common)
        dismissCheckTimer = timer
    }

    private func stopDismissMonitor() {
        dismissCheckTimer?.invalidate()
        dismissCheckTimer = nil
    }

    func evaluateMouseHoverZone() {
        if !panel.isVisible {
            stopDismissMonitor()
            return
        }
        if shouldHoldPanelOpen || isClosing || environment.pressedButtons() != 0 {
            outsideSince = nil
            return
        }

        let mouse = environment.mouse()
        if let btnFrame = statusButtonScreenFrame() {
            let inMenuBarStrip = mouse.y >= (btnFrame.minY - 2)
            let horizontallyOutsideOurButton = (mouse.x < btnFrame.minX || mouse.x > btnFrame.maxX)
            if (inMenuBarStrip && horizontallyOutsideOurButton) || hasCompetingPopupOrNotification(near: btnFrame) {
                forceHideImmediately()
                return
            }
        }

        let panelZone = panel.frame.insetBy(dx: -4, dy: -4)
        var inside = panelZone.contains(mouse)

        if !inside, let btnFrame = statusButtonScreenFrame() {
            let statusZone = btnFrame.insetBy(dx: 0, dy: -2)
            let gapHeight = max(0, btnFrame.minY - panel.frame.maxY)
            let bridgeRect = NSRect(
                x: min(btnFrame.minX - 8, panel.frame.midX - 30),
                y: panel.frame.maxY - 2,
                width: max(btnFrame.width + 16, 60),
                height: gapHeight + 4
            )
            inside = statusZone.contains(mouse) || bridgeRect.contains(mouse)
        }

        if inside {
            outsideSince = nil
        } else {
            let now = Date()
            if let since = outsideSince {
                if now.timeIntervalSince(since) >= 0.08 {
                    hidePanelAnimated()
                }
            } else {
                outsideSince = now
            }
        }
    }

    private func showContextMenu() {
        guard let button = statusItem.button else { return }
        forceHideImmediately()

        let menu = NSMenu()
        let refreshItem = NSMenuItem(title: "立即刷新全部额度", action: #selector(menuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let pinTitle = viewModel.isPinned ? "取消固定悬浮面板" : "固定悬浮面板"
        let pinItem = NSMenuItem(title: pinTitle, action: #selector(menuTogglePin), keyEquivalent: "p")
        pinItem.target = self
        menu.addItem(pinItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出悬浮额度栏", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        environment.showMenu(menu, button)
    }

    @objc func menuRefresh() { Task { await viewModel.refresh(force: true) } }

    @objc func menuTogglePin() {
        viewModel.isPinned.toggle()
        if viewModel.isPinned { showPanel() } else { forceHideImmediately() }
    }

    @objc func menuOpenSettings() {
        viewModel.openSettings()
        showPanel()
    }

    @objc func menuQuit() { environment.terminate() }

    func syncGemini() { viewModel.syncGemini() }
    func connectClaude() { viewModel.connectClaude() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: HoverStatusBarController?

    struct Environment {
        var anotherInstance: @MainActor () -> Bool = {
            guard let bundleID = Bundle.main.bundleIdentifier else { return false }
            return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }
        }
        var configureApplication: @MainActor () -> Void = {
            if NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
        }
        var makeController: @MainActor () -> HoverStatusBarController = { HoverStatusBarController() }
        var installMenu: @MainActor (NSMenu) -> Void = { NSApp.mainMenu = $0 }
        var terminate: @MainActor () -> Void = { NSApp.terminate(nil) }
        var stopCommands: () -> Void = { ClaudeCommand.terminateAll() }
        var arguments: [String] = ProcessInfo.processInfo.arguments
    }
    private let environment: Environment
    init(environment: Environment = Environment()) {
        self.environment = environment
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if environment.anotherInstance() { environment.terminate(); return }
        environment.configureApplication()
        installStandardEditMenu()
        self.controller = environment.makeController()
        // Explicit local launch action uses the same permission and sync flow as the card.
        if environment.arguments.contains("--connect-claude") { controller?.connectClaude() }
        if environment.arguments.contains("--sync-gemini") {
            controller?.syncGemini()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.stop()
        environment.stopCommands()
    }

    private func installStandardEditMenu() {
        let mainMenu = NSMenu()
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        environment.installMenu(mainMenu)
    }
}

@main
struct AIQuotaHoverMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
