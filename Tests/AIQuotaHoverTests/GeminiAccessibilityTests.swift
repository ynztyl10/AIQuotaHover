import ApplicationServices
import Foundation
import Testing
@testable import AIQuotaHover

struct GeminiAccessibilityTests {
    final class Tree {
        var attributes: [pid_t: [String: CFTypeRef]] = [:]
        func node(_ attrs: [String: CFTypeRef] = [:]) -> AXUIElement {
            let id = pid_t(1_000_000 + attributes.count)
            attributes[id] = attrs
            return AXUIElementCreateApplication(id)
        }
        func attribute(_ node: AXUIElement, key: String) -> CFTypeRef? {
            var pid: pid_t = 0; AXUIElementGetPid(node, &pid)
            return attributes[pid]?[key]
        }
        func text(_ value: String, role: String = kAXStaticTextRole) -> AXUIElement {
            node([kAXRoleAttribute: role as CFString, kAXValueAttribute: value as CFString, kAXTitleAttribute: value as CFString, kAXDescriptionAttribute: String(repeating: "x", count: 201) as CFString])
        }
    }

    @Test func readsOnlySettingsLabelsAndSkipsEditablePrivateContent() throws {
        let tree = Tree()
        let privateInput = tree.text("private fixture", role: kAXTextFieldRole)
        let labels = [privateInput] + ["Current usage", "25% used", "Weekly limit", "80% used"].map { tree.text($0) }
        let settings = tree.node([kAXTitleAttribute: "Gemini – Settings" as CFString, kAXChildrenAttribute: labels as CFArray])
        let unrelated = tree.node([kAXTitleAttribute: "Chat" as CFString])
        let unnamed = tree.node()
        let root = tree.node([kAXWindowsAttribute: [unnamed, unrelated, settings] as CFArray])
        let access = GeminiDesktopQuota.Accessibility(isTrusted: { true }, application: { root }, attribute: tree.attribute)
        let quota = try GeminiDesktopQuota.read(accessibility: access)
        #expect(quota.remainingPercent == 20)
        #expect(quota.quotaDetails?.contains("private") == false)
        #expect(quota.geminiSyncedAt != nil)
    }

    @Test func permissionsMissingAppAndIncompleteWindowsStayUnknown() {
        let tree = Tree(), empty = tree.node(), settings = tree.node([kAXTitleAttribute: "设置" as CFString])
        let root = tree.node([kAXWindowsAttribute: [settings] as CFArray])
        for (trusted, node, expected) in [(false, Optional(root), GeminiDesktopQuota.ReadError.permissionRequired), (true, nil, .openApp), (true, Optional(empty), .openLimits), (true, Optional(root), .unavailable)] {
            #expect(throws: expected) { try GeminiDesktopQuota.read(accessibility: .init(isTrusted: { trusted }, application: { node }, attribute: tree.attribute)) }
        }
    }

    @Test func pathologicalTreesAreBoundedByDepthCountAndTime() {
        for scenario in ["depth", "count", "time"] {
            let tree = Tree()
            var child = tree.node()
            if scenario == "depth" {
                for _ in 0..<45 { child = tree.node([kAXChildrenAttribute: [child] as CFArray]) }
            } else if scenario == "count" {
                child = tree.node([kAXChildrenAttribute: (0..<1001).map { _ in tree.node() } as CFArray])
            }
            let settings = tree.node([kAXTitleAttribute: "Settings" as CFString, kAXChildrenAttribute: [child] as CFArray])
            let root = tree.node([kAXWindowsAttribute: [settings] as CFArray])
            var ticks = 0.0
            #expect(throws: GeminiDesktopQuota.ReadError.unavailable) {
                try GeminiDesktopQuota.read(accessibility: .init(isTrusted: { true }, application: { root }, attribute: tree.attribute, uptime: { ticks += scenario == "time" ? 6 : 0; return ticks }))
            }
        }
    }
}
