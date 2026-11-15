import AppKit

@MainActor @Observable
final class SendToCoordinator {
    /// A pickup never meant to open the launcher, so leaving it closes the palette as well.
    enum Origin: Equatable {
        case window
        case heldShortcut
        case clipEdge(ClipEdgeMagnet)
    }

    private unowned let core: AppCore
    @ObservationIgnored private let controller = SendToController()
    @ObservationIgnored private let magnet = SendToMagnet()
    @ObservationIgnored private let sources = NSMapTable<NSWindow, SendToSource.SourceView>.weakToWeakObjects()
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var delivery: Task<Void, Never>?
    private(set) var isPresented = false

    init(core: AppCore) { self.core = core }

    isolated deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        delivery?.cancel()
    }

    func start() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { @MainActor [weak self] event in
            guard let self, core.hotKeys.recordingAction == nil,
                event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command, .shift],
                (ASCIIKeyboardLayout.character(for: event) ?? event.charactersIgnoringModifiers)?.lowercased() == "s"
            else { return event }
            if !event.isARepeat { request() }
            return nil
        }
    }

    func register(_ source: SendToSource.SourceView, in window: NSWindow) {
        sources.setObject(source, forKey: window)
    }

    func request() {
        guard !isPresented, !core.isShowingDialog else { return }
        isPresented = true
        let key = NSApp.keyWindow
        let parent = key?.parent ?? key
        let source = parent.flatMap { sources.object(forKey: $0) }
        let selected = Self.selectedText(in: parent, includingFieldEditor: source?.prefersSelectedText ?? true)
        let payload = selected.map(SendToPayload.text) ?? source?.payload?()
        present(
            payload, source: selected == nil ? source?.label ?? "Selected item" : "Selected text",
            parent: parent, origin: .window)
    }

    /// A held launcher shortcut: whatever the app the palette displaced has selected.
    @discardableResult
    func pickUp(from app: NSRunningApplication?, over parent: NSWindow?) -> Bool {
        guard !isPresented, !core.isShowingDialog, let app, !app.isTerminated,
            let pickup = SendToPickup.capture(
                bundleID: app.bundleIdentifier,
                appName: app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? "",
                finderPaths: FinderSelection.paths,
                selectedText: {
                    Permissions.isAccessibilityTrusted() ? AccessibilityText.selection(in: app) : nil
                })
        else { return false }
        isPresented = true
        present(pickup.payload, source: pickup.source, parent: parent, origin: .heldShortcut)
        return true
    }

    /// The launcher shortcut while ClipEdge holds a magnet: the clipboard it carries, sent onward.
    @discardableResult
    func offerClipEdgeMagnet(over parent: NSWindow?) -> Bool {
        let pasteboard = NSPasteboard.general
        guard !isPresented, !core.isShowingDialog, let held = core.clipEdgeMagnets.held,
            core.settings.clipEdgeMagnetSend.accepts(held.kind), held.holds(changeCount: pasteboard.changeCount),
            Set(pasteboard.types ?? []).isDisjoint(with: ClipboardManager.sensitiveTypes),
            let payload = try? SendToService.snapshot(from: pasteboard)
        else { return false }
        isPresented = true
        present(payload, source: "ClipEdge", parent: parent, origin: .clipEdge(held))
        return true
    }

    private func present(_ payload: SendToPayload?, source: String, parent: NSWindow?, origin: Origin) {
        do {
            guard let resolved = try payload ?? SendToService.snapshot() else {
                isPresented = false
                core.showMessage("Select an item or copy something to send")
                return
            }
            let session = SendToSession(
                payload: resolved, source: payload == nil ? "Clipboard" : source,
                targets: try SendToService.targets(for: resolved))
            let metrics = core.settings.interfaceSize.metrics
            controller.show(
                session: session, parent: parent, metrics: metrics,
                swallowsHeldSpace: origin == .heldShortcut,
                cancel: { [weak self, weak parent] restoreFocus in
                    self?.cancel(restoreFocus: restoreFocus, from: parent, origin: origin)
                },
                send: { [weak self] target in self?.send(session.payload, to: target, origin: origin) })
            if origin == .heldShortcut { magnet.show(resolved, metrics: metrics) }
        } catch {
            isPresented = false
            core.showMessage(error.localizedDescription, tone: .danger)
        }
    }

    private func cancel(restoreFocus: Bool, from parent: NSWindow?, origin: Origin) {
        controller.close(restoreFocus: restoreFocus)
        magnet.hide()
        isPresented = false
        guard parent is PalettePanel else { return }
        switch origin {
        case .window:
            if !restoreFocus { core.paletteCoordinator.hidePalette(restoreFocus: false) }
        case .heldShortcut, .clipEdge:
            core.paletteCoordinator.hidePalette(restoreFocus: restoreFocus)
        }
    }

    private func send(_ payload: SendToPayload, to target: SendToTarget, origin: Origin) {
        controller.close(restoreFocus: false)
        magnet.hide()
        isPresented = false
        core.paletteCoordinator.hidePalette(restoreFocus: false)
        delivery?.cancel()
        delivery = Task { [weak self] in
            do {
                try await SendToService.send(payload, to: target)
                if case .clipEdge(let held) = origin { self?.core.clipEdgeMagnets.consume(held) }
            } catch is CancellationError {
                return
            } catch {
                self?.core.showMessage(error.localizedDescription, tone: .danger)
            }
        }
    }

    private static func selectedText(in window: NSWindow?, includingFieldEditor: Bool) -> String? {
        guard let editor = window?.firstResponder as? NSTextView,
            includingFieldEditor || !editor.isFieldEditor,
            !(editor.delegate is NSSecureTextField)
        else { return nil }
        let text = editor.string as NSString
        let range = editor.selectedRange()
        guard range.length > 0, range.location <= text.length,
            range.length <= text.length - range.location
        else { return nil }
        return text.substring(with: range)
    }
}
