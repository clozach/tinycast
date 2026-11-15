import AppKit
import SwiftUI

/// The picked-up item rides the pointer while a destination is chosen, like a ClipEdge magnet.
@MainActor
final class SendToMagnet {
    private static let pointerOffset = CGSize(width: 16, height: 18)
    private var panel: NSPanel?
    private var follow: Task<Void, Never>?

    isolated deinit { follow?.cancel() }

    func show(_ payload: SendToPayload, metrics: InterfaceMetrics) {
        hide()
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        panel.level = .dialog
        panel.isFloatingPanel = true
        panel.ignoresMouseEvents = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let hosting = NSHostingView(rootView: SendToMagnetCard(payload: payload).environment(\.metrics, metrics))
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        self.panel = panel
        place(panel)
        panel.orderFrontRegardless()
        follow = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled, let self, let panel = self.panel else { return }
                self.place(panel)
            }
        }
    }

    func hide() {
        follow?.cancel()
        follow = nil
        panel?.orderOut(nil)
        panel = nil
    }

    /// Below and right of the pointer, flipped at a screen edge so it never leaves the screen.
    private func place(_ panel: NSPanel) {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        guard let bounds = screen?.visibleFrame else { return }
        let size = panel.frame.size
        var origin = CGPoint(
            x: pointer.x + Self.pointerOffset.width, y: pointer.y - Self.pointerOffset.height - size.height)
        if origin.x + size.width > bounds.maxX { origin.x = pointer.x - Self.pointerOffset.width - size.width }
        if origin.y < bounds.minY { origin.y = pointer.y + Self.pointerOffset.height }
        origin.x = min(max(origin.x, bounds.minX), bounds.maxX - size.width)
        origin.y = min(max(origin.y, bounds.minY), bounds.maxY - size.height)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }
}

private struct SendToMagnetCard: View {
    let payload: SendToPayload
    @Environment(\.metrics) private var metrics

    var body: some View {
        HStack(spacing: metrics.spacing.md) {
            icon
            Text(verbatim: payload.displayTitle)
                .font(metrics.typography.rowTitle)
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(2)
                .frame(maxWidth: 240, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, metrics.spacing.md)
        .padding(.vertical, metrics.spacing.sm)
        .background(Theme.Colors.panelScrim)
        .background(GlassEffectView())
        .clipShape(RoundedRectangle(cornerRadius: metrics.radius.menuRow, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Holding \(payload.displayTitle)"))
    }

    @ViewBuilder private var icon: some View {
        if let first = payload.openItems.first, first.isFileURL, payload.openItems.count == 1 {
            MenuFileIcon(path: first.path)
        } else {
            SymbolImage(name: symbolName, size: metrics.size.menuIcon)
        }
    }

    private var symbolName: String {
        switch payload {
        case .files: "doc.on.doc"
        case .image: "photo"
        case .text, .pasteboard: payload.openItems.isEmpty ? "text.alignleft" : "link"
        }
    }
}
