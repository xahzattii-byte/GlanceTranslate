import AppKit
import ApplicationServices
import CoreGraphics

protocol SelectionMonitorDelegate: AnyObject {
    func selectionMonitor(_ monitor: SelectionMonitor, didDetect text: String, at point: NSPoint)
    func selectionMonitorDidBecomeTrusted(_ monitor: SelectionMonitor)
}

final class SelectionMonitor {
    static let shared = SelectionMonitor()

    weak var delegate: SelectionMonitorDelegate?

    private var mouseMonitor: Any?
    private var keyMonitor: Any?
    private var clipboardTimer: Timer?
    private var permissionTimer: Timer?
    private var monitorsInstalled = false
    private var lastText = ""
    private var lastFire = Date.distantPast
    private var lastChangeCount = 0
    private var didDrag = false
    private var downPoint: NSPoint?
    private var fallbackInFlight = false
    private var nextAllowedCopy = Date.distantPast

    var isTrusted: Bool { AXIsProcessTrusted() }

    func start() {
        Diagnostics.log("monitor.start trusted=\(isTrusted)")
        if isTrusted {
            installMonitors()
        } else {
            watchForPermission()
        }
    }

    /// Shows the system consent prompt and starts polling for the grant.
    func requestPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        watchForPermission()
    }

    // MARK: Permission

    private func watchForPermission() {
        guard permissionTimer == nil else { return }
        Diagnostics.log("accessibility NOT trusted - waiting for grant, no mouse monitor installed")
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self = self else { return }
            if self.isTrusted {
                Diagnostics.log("accessibility grant detected")
                timer.invalidate()
                self.permissionTimer = nil
                self.installMonitors()
                self.delegate?.selectionMonitorDidBecomeTrusted(self)
            }
        }
    }

    // MARK: Global event monitors

    private func installMonitors() {
        guard !monitorsInstalled else { return }
        monitorsInstalled = true
        Diagnostics.log("global monitors installed (drag/double-click + Option-T)")

        // Only react to real selection gestures: a drag, or a double/triple click.
        // Plain single clicks are ignored so we never send a stray Cmd+C.
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            guard let self = self else { return }
            switch event.type {
            case .leftMouseDown:
                self.didDrag = false
                self.downPoint = NSEvent.mouseLocation
            case .leftMouseDragged:
                self.didDrag = true
            case .leftMouseUp:
                let up = NSEvent.mouseLocation
                var moved = false
                if let down = self.downPoint {
                    let dx = up.x - down.x
                    let dy = up.y - down.y
                    // Require a real drag (>=15pt) AND drag events. A loose
                    // threshold made ordinary clicks look like selections,
                    // which sent Cmd+C to apps with nothing selected and made
                    // macOS play the "dong" beep on every click.
                    moved = (dx * dx + dy * dy) > 225
                }
                let dragged = self.didDrag && moved
                let multiClick = event.clickCount >= 2
                self.didDrag = false
                self.downPoint = nil
                guard dragged || multiClick else { return }
                Diagnostics.log("selection gesture drag=\(dragged) moved=\(moved) clickCount=\(event.clickCount)")
                let point = NSEvent.mouseLocation
                // Give the host app time to commit its selection.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                    self.capture(at: point)
                }
            default:
                break
            }
        }

        // Fallback hotkey: Option + T.
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self = self,
                  event.modifierFlags.contains(.option),
                  !event.modifierFlags.contains(.command),
                  !event.modifierFlags.contains(.control),
                  event.charactersIgnoringModifiers?.lowercased() == "t" else { return }
            Diagnostics.log("Option-T pressed")
            let point = NSEvent.mouseLocation
            DispatchQueue.main.async { self.capture(at: point) }
        }

        lastChangeCount = NSPasteboard.general.changeCount
        if AppSettings.shared.clipboardFallback {
            startClipboardWatch()
        }
    }

    func setClipboardFallback(_ enabled: Bool) {
        if enabled {
            startClipboardWatch()
        } else {
            clipboardTimer?.invalidate()
            clipboardTimer = nil
        }
    }

    /// Called after this app writes to the pasteboard, so the clipboard
    /// fallback does not mistake our own write for a new user selection.
    func syncClipboardBaseline() {
        lastChangeCount = NSPasteboard.general.changeCount
    }

    private func startClipboardWatch() {
        guard clipboardTimer == nil, monitorsInstalled else { return }
        lastChangeCount = NSPasteboard.general.changeCount
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self, AppSettings.shared.isEnabled else { return }
            let board = NSPasteboard.general
            guard board.changeCount != self.lastChangeCount else { return }
            self.lastChangeCount = board.changeCount
            self.emit(board.string(forType: .string), at: NSEvent.mouseLocation)
        }
    }

    // MARK: Capture pipeline: AX -> simulated Cmd+C

    private func capture(at point: NSPoint) {
        // Paused means do nothing at all - in particular never send Cmd+C.
        guard AppSettings.shared.isEnabled else {
            Diagnostics.log("capture skipped: app paused")
            return
        }
        if let text = readSelectedText() {
            Diagnostics.log("ax path ok len=\(text.count)")
            emit(text, at: point)
            return
        }
        Diagnostics.log("ax path failed -> clipboard fallback")
        captureViaCommandC(at: point)
    }

    /// Many apps (Word, XMind, Electron, Chromium...) do not expose the selection
    /// through AX. Sending Cmd+C to the frontmost app and reading the pasteboard is
    /// the only universally reliable route. The original pasteboard is restored.
    private func captureViaCommandC(at point: NSPoint) {
        guard AppSettings.shared.isEnabled else { return }
        guard AppSettings.shared.autoCopyFallback else {
            Diagnostics.log("clipboard fallback disabled in settings")
            return
        }
        guard !fallbackInFlight else { return }
        guard Date() >= nextAllowedCopy else {
            Diagnostics.log("clipboard fallback skipped: cooldown after an empty copy")
            return
        }
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier == Bundle.main.bundleIdentifier {
            Diagnostics.log("skip Cmd+C: frontmost app is ourselves")
            return
        }

        fallbackInFlight = true
        let board = NSPasteboard.general
        let before = board.changeCount

        // Snapshot every pasteboard item so rich content survives.
        let saved: [NSPasteboardItem] = (board.pasteboardItems ?? []).compactMap { original in
            let item = NSPasteboardItem()
            for type in original.types {
                if let data = original.data(forType: type) {
                    item.setData(data, forType: type)
                }
            }
            return item.types.isEmpty ? nil : item
        }

        let source = CGEventSource(stateID: .hidSystemState)
        let keyCode = CGKeyCode(8)  // kVK_ANSI_C
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
        Diagnostics.log("simulated Cmd+C sent to frontmost app")

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self = self else { return }
            var captured: String?
            if board.changeCount != before {
                captured = board.string(forType: .string)
            }
            if !saved.isEmpty {
                board.clearContents()
                _ = board.writeObjects(saved)
            }
            self.syncClipboardBaseline()
            self.fallbackInFlight = false
            let hasText = !(captured?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            // Back off hard after an empty copy: the host app most likely just
            // played a beep, so do not repeat it on every subsequent click.
            self.nextAllowedCopy = Date().addingTimeInterval(hasText ? 0.6 : 2.5)
            Diagnostics.log("clipboard fallback len=\(captured?.count ?? -1) cooldown=\(hasText ? 0.6 : 2.5)s")
            self.emit(captured, at: point, force: true)
        }
    }

    // MARK: Emission

    private func emit(_ raw: String?, at point: NSPoint, force: Bool = false) {
        guard AppSettings.shared.isEnabled else {
            Diagnostics.log("emit blocked: app paused")
            return
        }
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            Diagnostics.log("emit blocked: empty selection")
            return
        }
        if text.count > TextClassifier.maxLength {
            text = String(text.prefix(TextClassifier.maxLength))
        }
        let now = Date()
        // Even forced captures (clipboard fallback / hotkey) must not double-fire
        // on a rapid gesture, otherwise two action bars get built back to back.
        let minimumInterval: TimeInterval = force ? 0.6 : 1.2
        if text == lastText && now.timeIntervalSince(lastFire) < minimumInterval {
            Diagnostics.log("emit blocked: debounce")
            return
        }
        lastText = text
        lastFire = now
        Diagnostics.log("emit -> delegate delegate=\(delegate == nil ? "NIL" : "ok") len=\(text.count)")
        delegate?.selectionMonitor(self, didDetect: text, at: point)
    }

    // MARK: Accessibility text extraction

    private func readSelectedText() -> String? {
        let system = AXUIElementCreateSystemWide()
        var appRef: CFTypeRef?
        let appStatus = AXUIElementCopyAttributeValue(
            system,
            kAXFocusedApplicationAttribute as CFString,
            &appRef
        )
        guard appStatus == .success, let appRef = appRef else {
            Diagnostics.log("ax focusedApplication failed status=\(appStatus.rawValue)")
            return nil
        }
        let application = appRef as! AXUIElement

        // Never trigger on our own panels.
        var pid: pid_t = 0
        if AXUIElementGetPid(application, &pid) == .success,
           let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier == pid,
           front.bundleIdentifier == Bundle.main.bundleIdentifier {
            return nil
        }

        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            application,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        ) == .success, let focusedRef = focusedRef {
            var budget = 60
            if let text = findSelectedText(
                in: focusedRef as! AXUIElement,
                depth: 0,
                budget: &budget
            ) {
                return text
            }
        }

        // Some apps keep the selection deep inside the focused window's tree.
        var windowRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            application,
            kAXFocusedWindowAttribute as CFString,
            &windowRef
        ) == .success, let windowRef = windowRef {
            var budget = 80
            if let text = findSelectedText(
                in: windowRef as! AXUIElement,
                depth: 0,
                budget: &budget
            ) {
                return text
            }
        }
        Diagnostics.log("ax: no selected text available")
        return nil
    }

    /// Bounded depth-first walk looking for any element exposing a selection.
    private func findSelectedText(
        in element: AXUIElement,
        depth: Int,
        budget: inout Int
    ) -> String? {
        guard depth <= 6, budget > 0 else { return nil }
        budget -= 1

        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String,
           role == "AXSecureTextField" || role == "AXPasswordField" {
            return nil
        }

        var selectedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            &selectedRef
        ) == .success,
           let text = selectedRef as? String,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }

        // Word / WebKit / Chrome expose selections as text marker ranges.
        var markerRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            element,
            "AXSelectedTextMarkerRange" as CFString,
            &markerRef
        ) == .success, let marker = markerRef {
            var textRef: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element,
                "AXStringForTextMarkerRange" as CFString,
                marker,
                &textRef
            ) == .success,
               let text = textRef as? String,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
        }

        var rangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeRef
        ) == .success, let range = rangeRef {
            var textRef: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element,
                kAXStringForRangeParameterizedAttribute as CFString,
                range,
                &textRef
            ) == .success,
               let text = textRef as? String,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
        }

        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            element,
            kAXChildrenAttribute as CFString,
            &childrenRef
        ) == .success, let children = childrenRef as? [AXUIElement] {
            for child in children.prefix(40) {
                if let found = findSelectedText(in: child, depth: depth + 1, budget: &budget) {
                    return found
                }
            }
        }
        return nil
    }
}
