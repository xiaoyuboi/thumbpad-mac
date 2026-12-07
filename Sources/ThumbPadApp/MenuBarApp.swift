import AppKit
import Combine
import SwiftUI

@main
@MainActor
final class ThumbPadAppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var controller: AppController!
    private var cancellables: Set<AnyCancellable> = []

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = ThumbPadAppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = AppController()

        let hosting = NSHostingController(rootView: MenuBarPopoverView(controller: controller))
        hosting.sizingOptions = .preferredContentSize

        popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = hosting

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.action = #selector(togglePopover(_:))
            button.target = self
            updateStatusIcon()
        }

        controller.$connectedDeviceName
            .combineLatest(controller.$isAccessibilityGranted, controller.$isDragging, controller.$pendingPairRequest)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _, pending in
                self?.updateStatusIcon()
                if pending != nil, let self, !self.popover.isShown, let button = self.statusItem.button {
                    self.popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
                    NSApp.activate(ignoringOtherApps: true)
                    self.popover.contentViewController?.view.window?.makeKey()
                }
            }
            .store(in: &cancellables)
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.shutdown()
    }

    func popoverDidClose(_ notification: Notification) {
        controller?.collapsePairingQRIfPaired()
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            controller.refreshAccessibilityStatus()
            controller.refreshNetworkEndpoints()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let tooltip: String
        if controller.pendingPairRequest != nil {
            button.image = NSImage(systemSymbolName: "person.badge.key.fill", accessibilityDescription: "手标")
            tooltip = "手标 — 有 iPhone 请求配对，点击确认"
        } else if !controller.isAccessibilityGranted {
            button.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "手标")
            tooltip = "手标 — 需要开启辅助功能权限"
        } else if controller.isDragging {
            button.image = NSImage(systemSymbolName: "hand.draw.fill", accessibilityDescription: "手标")
            tooltip = "手标 — 正在拖拽锁定"
        } else if let name = controller.connectedDeviceName {
            button.image = Self.makeBrandMenuBarIcon(connected: true)
            tooltip = "手标 — 已连接：\(name)"
        } else {
            button.image = Self.makeBrandMenuBarIcon(connected: false)
            tooltip = "手标 — 等待 iPhone 连接"
        }
        button.image?.isTemplate = true
        button.toolTip = tooltip
    }

    /// Crisp 18x18pt monochrome template glyph mirroring the brand's rounded trackpad frame + centered pointer arrow.
    private static func makeBrandMenuBarIcon(connected: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: true) { _ in
            NSColor.black.set()

            let frameRect = NSRect(x: 1.75, y: 1.75, width: 14.5, height: 14.5)
            let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 3.6, yRadius: 3.6)
            framePath.lineWidth = connected ? 1.65 : 1.35
            framePath.stroke()

            // Crisp centered macOS pointer arrow matching AppIcon proportions
            let cursor = NSBezierPath()
            cursor.move(to: NSPoint(x: 6.7, y: 4.8))
            cursor.line(to: NSPoint(x: 6.7, y: 11.7))
            cursor.line(to: NSPoint(x: 8.6, y: 10.1))
            cursor.line(to: NSPoint(x: 10.0, y: 13.0))
            cursor.line(to: NSPoint(x: 11.2, y: 12.45))
            cursor.line(to: NSPoint(x: 9.8, y: 9.55))
            cursor.line(to: NSPoint(x: 12.2, y: 9.55))
            cursor.close()
            cursor.lineJoinStyle = .round

            if connected {
                NSColor.black.setFill()
                cursor.fill()
            } else {
                NSColor.black.withAlphaComponent(0.75).setFill()
                cursor.fill()
            }
            return true
        }
        img.isTemplate = true
        return img
    }
}

struct MenuBarPopoverView: View {
    @ObservedObject var controller: AppController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerSection

            if let pending = controller.pendingPairRequest {
                pendingPairSection(pending)
            }

            if let err = controller.serverError {
                Text(err)
                    .font(.caption)
                    .foregroundColor(.red)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.12))
                    .cornerRadius(8)
            }

            if !controller.isAccessibilityGranted {
                accessibilityWarningSection
            }

            if controller.isPairingQRExpanded {
                Divider()
                pairingQRSection
            }

            Divider()

            settingsSection

            Divider()

            footerSection
        }
        .padding(14)
        .frame(width: 280)
    }

    private func pendingPairSection(_ pending: PendingPairRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .foregroundColor(.accentColor)
                Text("「\(pending.deviceName)」请求配对")
                    .font(.caption.bold())
            }
            HStack {
                Text("核对手机 4 位码：")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Text(pending.code)
                    .font(.system(.title3, design: .monospaced).bold())
                    .foregroundColor(.primary)
            }
            HStack(spacing: 8) {
                Button("允许配对") {
                    controller.approvePendingPairRequest()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button("拒绝") {
                    controller.rejectPendingPairRequest()
                }
                .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.14))
        .cornerRadius(10)
    }

    private var headerSection: some View {
        HStack(spacing: 9) {
            if let appIcon = NSApp.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 28, height: 28)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("手标")
                    .font(.headline)
                if let name = controller.connectedDeviceName {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(controller.isDragging ? Color.orange : Color.green)
                            .frame(width: 7, height: 7)
                        Text(controller.isDragging ? "已连接：\(name) · 拖拽中" : "已连接：\(name)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color.gray.opacity(0.6))
                            .frame(width: 7, height: 7)
                        Text(controller.serverPort > 0 ? "等待连接" : "服务未启动")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            Spacer()
            if controller.connectedDeviceName != nil {
                Button("断开") {
                    controller.disconnectActiveDevice()
                }
                .controlSize(.small)
            }
        }
    }

    private var accessibilityWarningSection: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("需要「辅助功能」权限")
                    .font(.caption.bold())
                Text("授权后才能控制光标")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("去授权") {
                controller.requestAccessibilityPermission()
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(Color.orange.opacity(0.12))
        .cornerRadius(8)
    }

    private var pairingQRSection: some View {
        VStack(spacing: 8) {
            if let image = controller.qrImage {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 156, height: 156)
                    .padding(8)
                    .background(Color.white)
                    .cornerRadius(10)
            }

            if controller.pairingSecondsLeft > 0 {
                Text("手机扫码配对（\(controller.pairingSecondsLeft)s 内有效）")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            } else {
                HStack(spacing: 8) {
                    Text("配对码已过期")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Button("重新生成") {
                        controller.openPairingWindow()
                    }
                    .controlSize(.mini)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("自然滚动")
                    .font(.caption)
                Spacer()
                Toggle("", isOn: $controller.naturalScroll)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            HStack {
                Text("连接时防息屏")
                    .font(.caption)
                Spacer()
                Toggle("", isOn: $controller.preventSleepWhenConnected)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
    }

    private var footerSection: some View {
        HStack(spacing: 6) {
            Button(pairingToggleLabel) {
                controller.togglePairingQR()
            }
            .controlSize(.small)

            if !controller.trustedDevices.isEmpty {
                Button("重置配对") {
                    controller.revokeAllDevices()
                }
                .controlSize(.small)
                .foregroundColor(.red)
            }

            Spacer()

            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .controlSize(.small)
        }
    }

    private var pairingToggleLabel: String {
        if !controller.isPairingQRExpanded {
            return "配对新设备"
        }
        return controller.trustedDevices.isEmpty ? "刷新码" : "收起码"
    }
}
