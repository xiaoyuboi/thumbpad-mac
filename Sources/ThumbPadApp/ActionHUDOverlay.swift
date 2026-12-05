import AppKit
import CoreGraphics
import SwiftUI
import ThumbPadCore

/// Subtle, non-intrusive, click-through translucent floating HUD on Mac
/// confirming triggered shortcuts and console actions without stealing focus.
@MainActor
final class ActionHUDOverlay {
    private var panel: NSPanel?
    private var model = ActionHUDModel()
    private var hideWorkItem: DispatchWorkItem?
    private var showGeneration: UInt64 = 0

    func show(title: String, detail: String? = nil, nearQuartzPoint quartzPoint: CGPoint) {
        model.title = title
        model.detail = detail
        showGeneration &+= 1
        let gen = showGeneration

        let panel = ensurePanel()
        if let hosting = panel.contentViewController as? NSHostingController<ActionHUDView> {
            hosting.view.layoutSubtreeIfNeeded()
            let fitting = hosting.sizeThatFits(in: NSSize(width: 360, height: 80))
            let width = max(132, min(320, ceil(fitting.width)))
            let height = max(44, ceil(fitting.height))
            let frame = computeBottomCenterFrame(width: width, height: height, nearQuartzPoint: quartzPoint)
            panel.setFrame(frame, display: true)
        }

        hideWorkItem?.cancel()

        // Avoid flickering to 0 when tapping rapidly (e.g. holding volume/brightness).
        let alreadyVisible = panel.isVisible && panel.alphaValue > 0.15
        if !alreadyVisible {
            panel.alphaValue = 0.0
        }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = alreadyVisible ? 0.06 : 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0.84
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.showGeneration == gen, let panel = self.panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.26
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, self.showGeneration == gen else { return }
                    self.panel?.orderOut(nil)
                }
            })
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.68, execute: work)
    }

    nonisolated static func formatShortcutFeedback(displayKey: String, modifiers: [KeyModifier], label: String?) -> (title: String, detail: String?) {
        let ordered: [KeyModifier] = [.ctrl, .opt, .shift, .cmd].filter { modifiers.contains($0) }
        let modStr = ordered.map { mod -> String in
            switch mod {
            case .cmd: return "⌘"
            case .ctrl: return "⌃"
            case .opt: return "⌥"
            case .shift: return "⇧"
            }
        }.joined(separator: " ")

        let keyText: String
        switch displayKey.lowercased() {
        case "space": keyText = "Space"
        case "return": keyText = "↵"
        case "escape": keyText = "Esc"
        case "tab": keyText = "⇥"
        case "delete": keyText = "⌫"
        case "forwarddelete": keyText = "⌦"
        case "up": keyText = "↑"
        case "down": keyText = "↓"
        case "left": keyText = "←"
        case "right": keyText = "→"
        default: keyText = displayKey.uppercased()
        }
        let combo = modStr.isEmpty ? keyText : "\(modStr) \(keyText)"

        if let label, !label.isEmpty, label != combo {
            return (label, combo)
        }
        return (combo, nil)
    }

    nonisolated static func formatMediaFeedback(_ action: MediaAction) -> (title: String, detail: String?) {
        switch action {
        case .playPause: return ("播放 / 暂停", "⏯")
        case .prevTrack: return ("上一曲", "⏮")
        case .nextTrack: return ("下一曲", "⏭")
        case .volumeUp: return ("音量 +", "🔊")
        case .volumeDown: return ("音量 −", "🔈")
        case .mute: return ("静音切换", "🔇")
        case .brightnessUp: return ("亮度 +", "🔆")
        case .brightnessDown: return ("亮度 −", "🔅")
        }
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel { return existing }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 180, height: 48),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.contentViewController = NSHostingController(rootView: ActionHUDView(model: model))
        self.panel = panel
        return panel
    }

    private func computeBottomCenterFrame(width: CGFloat, height: CGFloat, nearQuartzPoint quartzPoint: CGPoint) -> NSRect {
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let appKitPoint = CGPoint(x: quartzPoint.x, y: primaryHeight - quartzPoint.y)
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(appKitPoint) }) ?? NSScreen.main
        let visible = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = visible.midX - width / 2
        let y = visible.minY + 64
        return NSRect(x: x, y: y, width: width, height: height)
    }
}

@MainActor
private final class ActionHUDModel: ObservableObject {
    @Published var title: String = ""
    @Published var detail: String? = nil
}

private struct ActionHUDView: View {
    @ObservedObject var model: ActionHUDModel

    var body: some View {
        HStack(spacing: 10) {
            Text(model.title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)

            if let detail = model.detail {
                Text(detail)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.45, green: 0.82, blue: 0.99))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(0.76))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .fixedSize()
    }
}
