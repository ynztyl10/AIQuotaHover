import AppKit
import SwiftUI
import Testing
@testable import AIQuotaHover

@MainActor @Suite(.serialized)
struct PanelFocusTests {
    // Record window ordering without putting a test window over the user's work.
    private final class RecordingPanel: FloatingHoverPanel {
        var recordedVisible = false
        var events: [String] = []
        override var isVisible: Bool { recordedVisible }
        override func orderOut(_ sender: Any?) {
            events.append("out")
            recordedVisible = false
        }
        override func orderFrontRegardless() {
            events.append(allowsKeyStatus ? "front-editable" : "front-passive")
            recordedVisible = true
        }
    }

    @Test func passivePanelDoesNotAcceptTyping() {
        _ = NSApplication.shared
        let panel = RecordingPanel(contentRect: .zero)
        let host = SilentHostingView(rootView: Text("Quota"))
        #expect(!panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(!host.acceptsFirstResponder)
        #expect(host.inputContext == nil)
        #expect(!panel.makeFirstResponder(NSTextField()))
        var clears = 0
        panel.endTextEditing(preservingVisibility: true) { clears += 1 }
        #expect(clears == 0)
        #expect(panel.events.isEmpty)
    }

    @Test(arguments: [true, false])
    func finishingEditingOrdersOutBeforeDisablingInput(preserve: Bool) {
        _ = NSApplication.shared
        let panel = RecordingPanel(contentRect: .zero)
        panel.recordedVisible = true
        panel.allowsKeyStatus = true
        #expect(panel.canBecomeKey)
        panel.endTextEditing(preservingVisibility: preserve) {
            #expect(panel.events == ["out"])
            #expect(panel.allowsKeyStatus)
            panel.events.append("clear")
        }
        #expect(!panel.canBecomeKey)
        #expect(panel.recordedVisible == preserve)
        #expect(panel.events == (preserve ? ["out", "clear", "front-passive"] : ["out", "clear"]))
        panel.endTextEditing(preservingVisibility: true) { Issue.record("Already released") }
    }

    @Test func hiddenEditorIsNeverShownDuringCleanup() {
        _ = NSApplication.shared
        let panel = RecordingPanel(contentRect: .zero)
        panel.allowsKeyStatus = true
        panel.endTextEditing(preservingVisibility: true) {}
        #expect(panel.events == ["out"])
        #expect(!panel.recordedVisible)
        #expect(!panel.allowsKeyStatus)
    }
}
