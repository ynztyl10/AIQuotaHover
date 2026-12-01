import AppKit
import SwiftUI
import Testing
@testable import AIQuotaHover

@MainActor @Suite(.serialized)
struct HoverControllerTests {
    final class HiddenPanel: FloatingHoverPanel {
        var shown = false
        override var isVisible: Bool { shown }
        override func orderFrontRegardless() { shown = true }
        override func orderOut(_ sender: Any?) { shown = false }
        override func makeKey() {}
    }
    final class Input {
        var mouse = NSPoint(x: 310, y: 770)
        var modifiers: NSEvent.ModifierFlags = []
        var pressed = 0
        var event: NSEvent?
        var frame: NSRect? = NSRect(x: 300, y: 760, width: 40, height: 24)
        var windows: [[String: Any]]? = []
        var click: ((NSEvent) -> Void)?
        var menu: NSMenu?
        var quits = 0
        var removed = 0
        var environment: HoverStatusBarController.Environment {
            .init(mouse: { [self] in mouse }, modifiers: { [self] in modifiers }, pressedButtons: { [self] in pressed }, currentEvent: { [self] in event }, windowInfo: { [self] in windows }, buttonFrame: { [self] _ in frame }, addClickMonitor: { [self] handler in click = handler; return NSObject() }, removeClickMonitor: { [self] _ in removed += 1; click = nil }, showMenu: { [self] menu, _ in self.menu = menu }, terminate: { [self] in quits += 1 })
        }
    }
    static func mouseEvent(_ type: NSEvent.EventType, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
    }

    @Test func menuPanelFocusPinAndOutsideClickLifecycle() async throws {
        _ = NSApplication.shared
        let box = try TestSandbox()
        try await box.run { _ in
            let prefs = ModelFlowTests.prefs(box, enabled: [])
            let model = QuotaViewModel(prefs: prefs, automaticallyRefresh: false)
            let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            status.isVisible = false
            defer { NSStatusBar.system.removeStatusItem(status) }
            let panel = HiddenPanel(contentRect: NSRect(x: 0, y: 0, width: 336, height: 318)), input = Input()
            let controller = HoverStatusBarController(viewModel: model, panel: panel, statusItem: status, defaults: box.defaults, environment: input.environment)
            defer { controller.stop() }
            let button = try #require(status.button)
            controller.handleStatusItemClick(button) // no current event
            #expect(!panel.shown)
            input.event = Self.mouseEvent(.leftMouseUp)
            controller.handleStatusItemClick(button)
            #expect(panel.shown)
            #expect(!panel.ignoresMouseEvents)
            model.onRequestKeyFocus?()
            #expect(panel.allowsKeyStatus)
            model.onReleaseKeyFocus?()
            #expect(!panel.allowsKeyStatus)
            #expect(panel.shown)
            model.onEnsurePanelVisible?()
            model.onLayoutChange?()
            model.onExitInlineSettings?()
            prefs.showPercentInMenuBar = true
            for statusName in ["critical", "warning", "ok"] {
                model.onStatusChange?(ViewTests.quota(status: statusName))
                #expect(button.attributedTitle.string.contains("42%"))
            }
            prefs.showPercentInMenuBar = false
            model.onStatusChange?(nil)
            #expect(button.title.isEmpty)
            controller.togglePin()
            #expect(model.isPinned)
            controller.evaluateMouseHoverZone()
            controller.togglePin()
            #expect(!model.isPinned)
            input.mouse = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
            controller.evaluateMouseHoverZone()
            #expect(panel.shown)
            input.mouse = NSPoint(x: -1000, y: -1000)
            input.click?(Self.mouseEvent(.leftMouseDown))
            try await ModelFlowTests.settle { !panel.shown }
            #expect(input.removed > 0)
            controller.evaluateMouseHoverZone()
            model.onEnsurePanelVisible?()
            #expect(panel.shown)
            controller.handleStatusItemClick(button)
            #expect(!panel.shown)
            input.event = Self.mouseEvent(.rightMouseUp)
            controller.handleStatusItemClick(button)
            #expect(input.menu?.items.map(\.title).contains("立即刷新全部额度") == true)
            controller.menuTogglePin()
            #expect(model.isPinned && panel.shown)
            controller.menuTogglePin()
            #expect(!model.isPinned && !panel.shown)
            controller.menuOpenSettings()
            #expect(model.isShowingSettings && panel.shown)
            #expect(model.settingsPage == "settings" && model.focusedProviderID == nil)
            model.closeInlineSettings()
            controller.menuRefresh()
            controller.menuQuit()
            #expect(input.quits == 1)
            controller.stop(); controller.stop()
        }
    }

    @Test func hoverDelayDismissalAndCompetingWindows() async throws {
        _ = NSApplication.shared
        let box = try TestSandbox()
        try await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: []), automaticallyRefresh: false)
            let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            status.isVisible = false
            defer { NSStatusBar.system.removeStatusItem(status) }
            let panel = HiddenPanel(contentRect: NSRect(x: 0, y: 0, width: 336, height: 318)), input = Input()
            let controller = HoverStatusBarController(viewModel: model, panel: panel, statusItem: status, defaults: box.defaults, environment: input.environment)
            defer { controller.stop() }
            input.modifiers = .command; controller.scheduleHoverOpen()
            input.modifiers = []; input.pressed = 1; controller.scheduleHoverOpen()
            input.pressed = 0; controller.scheduleHoverOpen()
            try await ModelFlowTests.settle { panel.shown }
            controller.scheduleHoverOpen()
            input.pressed = 1; controller.evaluateMouseHoverZone(); #expect(panel.shown)
            input.pressed = 0
            input.mouse = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
            controller.evaluateMouseHoverZone(); #expect(panel.shown)
            input.mouse = NSPoint(x: 310, y: 758)
            controller.evaluateMouseHoverZone()
            input.mouse = NSPoint(x: -1000, y: -1000)
            controller.evaluateMouseHoverZone()
            try await Task.sleep(nanoseconds: 100_000_000)
            controller.evaluateMouseHoverZone()
            try await ModelFlowTests.settle { !panel.shown }
            controller.showPanel()
            controller.hidePanelAnimated()
            controller.showPanel() // a previous hide completion must not close this new presentation
            model.isPinned = true
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(panel.shown)
            model.isPinned = false
            input.mouse = NSPoint(x: 100, y: 780)
            controller.evaluateMouseHoverZone()
            #expect(!panel.shown)
            input.windows = nil
            #expect(!controller.hasCompetingPopupOrNotification(near: input.frame!))
            let height = NSScreen.screens.first?.frame.height ?? 900
            let bounds = CGRect(x: 300, y: height - 700, width: 200, height: 100).dictionaryRepresentation
            input.windows = [[:], [kCGWindowOwnerPID as String: ProcessInfo.processInfo.processIdentifier], [kCGWindowOwnerPID as String: NSNumber(value: 999999), kCGWindowLayer as String: 1, kCGWindowBounds as String: bounds]]
            #expect(controller.hasCompetingPopupOrNotification(near: input.frame!))
            controller.showPanel()
            controller.evaluateMouseHoverZone()
            #expect(!panel.shown)
            input.frame = nil
            controller.showPanel()
            #expect(!panel.shown)
            controller.forceHideImmediately()
        }
    }

    @Test func responderForwardsHoverEvents() {
        let responder = ButtonHoverResponder()
        var entered = 0, exited = 0
        responder.onEntered = { entered += 1 }; responder.onExited = { exited += 1 }
        let event = Self.mouseEvent(.leftMouseUp)
        responder.mouseEntered(with: event); responder.mouseExited(with: event)
        #expect(entered == 1 && exited == 1)
    }

    @Test func applicationStartupSingleInstanceMenuAndShutdown() async throws {
        _ = NSApplication.shared
        let box = try TestSandbox()
        await box.run { _ in
            let model = QuotaViewModel(prefs: ModelFlowTests.prefs(box, enabled: []), automaticallyRefresh: false,
                geminiController: GeminiSyncController(isTrusted: { true }, requestPermission: {}, read: { throw CancellationError() }),
                environment: .init(openURL: { _ in }, findExecutable: { _ in nil }))
            let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            status.isVisible = false
            defer { NSStatusBar.system.removeStatusItem(status); model.stop() }
            let controller = HoverStatusBarController(viewModel: model, panel: HiddenPanel(contentRect: .zero), statusItem: status, defaults: box.defaults, environment: Input().environment)
            var configured = 0, terminated = 0, stopped = 0, menu: NSMenu?
            for duplicate in [true, false] {
                let delegate = AppDelegate(environment: .init(anotherInstance: { duplicate }, configureApplication: { configured += 1 }, makeController: { controller }, installMenu: { menu = $0 }, terminate: { terminated += 1 }, stopCommands: { stopped += 1 }, arguments: ["app", "--connect-claude", "--sync-gemini"]))
                delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
                if duplicate { #expect(menu == nil && configured == 0 && terminated == 1) }
                else { #expect(configured == 1); #expect(menu?.items.first?.submenu?.items.map(\.title).contains("Paste") == true) }
                delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            }
            #expect(stopped == 2)
        }
    }
}
