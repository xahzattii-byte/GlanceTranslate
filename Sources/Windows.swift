import AppKit
import SwiftUI
import QuartzCore

final class FloatingPanel: NSPanel {
    /// Transparent margin so the spring overshoot can grow beyond 1.0 without
    /// being clipped by the window bounds (the top-right corner showed it).
    /// It only exists DURING the entrance animation (see tightenToContent).
    static let animationBleed: CGFloat = 40
    let logicalSize: NSSize
    private(set) var bleedActive = true

    init(size: NSSize) {
        logicalSize = size
        let bleed = FloatingPanel.animationBleed
        let outer = NSSize(width: size.width + bleed * 2, height: size.height + bleed * 2)
        super.init(
            contentRect: NSRect(origin: .zero, size: outer),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        ignoresMouseEvents = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// On-screen rectangle of the REAL, visible content. Anything outside it
    /// belongs to the app underneath and must never be swallowed by us.
    var visibleFrame: NSRect {
        let b = bleedActive ? FloatingPanel.animationBleed : 0
        return frame.insetBy(dx: b, dy: b)
    }

    /// The spring overshoot is over, so the transparent margin is no longer
    /// needed. Collapse the window to exactly the visible content: this is
    /// what keeps the rest of the screen clickable while the panel is up.
    func tightenToContent() {
        guard bleedActive else { return }
        bleedActive = false
        guard isVisible else { return }

        let b = FloatingPanel.animationBleed
        var f = frame
        f.origin.x += b
        f.origin.y += b
        f.size.width -= b * 2
        f.size.height -= b * 2

        // Rebase the inner content layer onto the window origin, so the glass
        // stays at exactly the same screen position after the resize.
        if let container = contentView {
            container.frame = NSRect(origin: .zero, size: logicalSize)
            container.subviews.first?.frame.origin = .zero
        }
        setFrame(f, display: true, animate: false)
        ignoresMouseEvents = false
    }
}

/// Lets clicks pass through the transparent bleed margin to the app below.
private final class BleedContainerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let inner = subviews.first, inner.frame.contains(point) else { return nil }
        return super.hitTest(point)
    }
}

/// Two-layer construction. Apple ships "thick + refractive" (.regular) and
/// "permanently transparent" (.clear) as mutually exclusive variants, so to
/// get BOTH we split them:
///   - a system .regular glass layer, faded with alphaValue for transparency;
///   - a separate content layer on top that is NEVER faded. It carries the
///     GlassRim optics (directional Fresnel highlight, inner bevel thickness,
///     BK7 chromatic dispersion), which therefore survive at every level.
/// The glass keeps an (empty) contentView so the system still takes its full
/// lensing render path, but no glyph is inside it to be faded.
private func glassHost<V: View>(size: NSSize, radius: CGFloat, root: V) -> NSView {
    let bleed = FloatingPanel.animationBleed
    let outer = NSSize(width: size.width + bleed * 2, height: size.height + bleed * 2)
    let container = BleedContainerView(frame: NSRect(origin: .zero, size: outer))
    let bounds = NSRect(origin: .zero, size: size)

    // All visible content lives in this inner view, centred inside the
    // transparent bleed margin. The spring animation scales THIS layer, so
    // overshoot grows into empty margin instead of being clipped by the window.
    let inner = NSView(frame: NSRect(x: bleed, y: bleed, width: size.width, height: size.height))
    inner.wantsLayer = true

    let glass = NSGlassEffectView(frame: bounds)
    glass.style = .regular
    glass.cornerRadius = radius
    glass.clipsToBounds = true
    glass.tintColor = NSColor.white.withAlphaComponent(0.03)
    if #available(macOS 27.0, *) {
        glass.effectIsInteractive = true
    }
    let backing = NSView(frame: bounds)
    backing.autoresizingMask = [.width, .height]
    glass.contentView = backing
    glass.alphaValue = AppSettings.shared.glassAlpha
    inner.addSubview(glass)

    let hosting = NSHostingView(rootView: root)
    hosting.frame = bounds
    hosting.autoresizingMask = [.width, .height]
    inner.addSubview(hosting)

    container.addSubview(inner)
    return container
}

final class PanelController {
    static let shared = PanelController()

    private var actionPanel: FloatingPanel?
    private var resultPanel: FloatingPanel?
    private var resultModel: ResultModel?
    private var activeText = ""
    private var anchor: NSPoint = .zero

    private var outsideMonitor: Any?
    private var escapeMonitor: Any?
    private var localEscapeMonitor: Any?
    private var pointerMonitor: Any?
    private var localPointerMonitor: Any?

    /// Pending "you ignored me" timer for the action bar.
    private var autoDismissWork: DispatchWorkItem?

    /// Every panel we create. Cleared on each new presentation so an orphaned
    /// window can never be stranded on screen after a rapid second selection.
    private var livePanels: [NSPanel] = []

    private func registerPanel(_ panel: NSPanel) {
        livePanels.append(panel)
    }

    private func closeAllPanels() {
        cancelAutoDismiss()
        for panel in livePanels {
            panel.orderOut(nil)
        }
        livePanels.removeAll()
        actionPanel = nil
        resultPanel = nil
        resultModel = nil
    }

    // MARK: Idle auto-dismiss for the action bar

    /// Start the countdown that takes the action bar away when it is ignored.
    private func scheduleAutoDismiss() {
        cancelAutoDismiss()
        guard AppSettings.shared.autoDismiss else { return }
        armAutoDismiss(after: AppSettings.autoDismissDelay)
    }

    private func armAutoDismiss(after delay: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let panel = self.actionPanel else { return }
            // Keep the bar alive while the pointer rests on it - vanishing from
            // under the cursor feels broken. Only the VISIBLE bar counts, never
            // the transient animation margin.
            let cursor = NSEvent.mouseLocation
            let visible = panel.visibleFrame.insetBy(dx: -8, dy: -8)
            if visible.contains(cursor) {
                self.armAutoDismiss(after: AppSettings.autoDismissRecheck)
                return
            }
            Diagnostics.log("action bar auto-dismissed after \(Int(delay * 1000))ms idle")
            self.hideActionBar()
        }
        autoDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelAutoDismiss() {
        autoDismissWork?.cancel()
        autoDismissWork = nil
    }

    /// Stop a pending idle dismissal - used when the menu option is switched off.
    func cancelPendingAutoDismiss() {
        cancelAutoDismiss()
    }

    // MARK: Stage 1 - the three-button action bar (no network work yet)

    func showActionBar(text: String, at point: NSPoint) {
        Diagnostics.log("showActionBar len=\(text.count) at=\(Int(point.x)),\(Int(point.y))")
        closeAllPanels()
        activeText = text
        anchor = point

        let size = NSSize(width: 150, height: 54)
        let panel = FloatingPanel(size: size)
        let view = ActionBarView(
            onTranslate: { [weak self] in self?.openResult() },
            onSpeak: { [weak self] in self?.speakOriginal() },
            onCopy: { [weak self] in self?.copyOriginal() }
        )
        panel.contentView = glassHost(size: size, radius: 18, root: view)
        // Keep the bar further away from the selected text so it does not
        // cover the original line (the result window keeps its old gap).
        place(panel, size: size, near: point, gap: 28)
        panel.orderFrontRegardless()
        registerPanel(panel)
        actionPanel = panel
        animateIn(panel, compact: true)
        installDismissMonitors()
        // If the bar is ignored it takes itself off screen again.
        scheduleAutoDismiss()
    }

    // MARK: Stage 2 - the 16:9 result window

    func openResult(text: String? = nil) {
        let source = text ?? activeText
        guard !source.isEmpty else { return }
        activeText = source
        closeAllPanels()

        let kind = TextClassifier.kind(of: source)
        let truncated = source.count >= TextClassifier.maxLength
        let model = ResultModel(text: source, kind: kind, truncated: truncated)
        resultModel = model

        let size = NSSize(width: 560, height: 315)
        let panel = FloatingPanel(size: size)
        let view = ResultView(
            model: model,
            ui: ViewAppearance(),
            onClose: { [weak self] in self?.hideAll() },
            onRetry: { [weak self] in self?.resultModel?.retry() },
            onCopy: { [weak self] in self?.copyResult() },
            onSpeak: { text, chinese, audio in
                SpeechPlayer.shared.play(word: text, audioURL: audio, chinese: chinese)
            }
        )
        panel.contentView = glassHost(size: size, radius: 24, root: view)
        let point = anchor == .zero ? NSEvent.mouseLocation : anchor
        place(panel, size: size, near: point)
        panel.orderFrontRegardless()
        registerPanel(panel)
        resultPanel = panel
        animateIn(panel, compact: false)
        installDismissMonitors()
        model.load()
    }

    // MARK: Clipboard

    private func writeToPasteboard(_ value: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(value, forType: .string)
        // Avoid the clipboard fallback treating our own write as a new selection.
        SelectionMonitor.shared.syncClipboardBaseline()
    }

    private func copyOriginal() {
        writeToPasteboard(activeText)
        // Every action button closes the bar immediately.
        hideActionBar()
    }

    /// Speak the selection straight from the action bar: no result window,
    /// no network lookup, the offline system voice responds immediately.
    private func speakOriginal() {
        guard !activeText.isEmpty else { return }
        let chinese = TextClassifier.isChineseDominant(activeText)
        SpeechPlayer.shared.speak(activeText, chinese: chinese)
        Diagnostics.log("action bar speak len=\(activeText.count) chinese=\(chinese)")
        hideActionBar()
    }

    private func copyResult() {
        guard let model = resultModel else { return }
        let value: String
        switch model.state {
        case .word(let card):
            value = card.definitions.isEmpty
                ? model.sourceText
                : card.definitions.joined(separator: "\n")
        case .sentence(let data):
            value = data.translation
        case .loading, .failure:
            value = model.sourceText
        }
        writeToPasteboard(value)
        model.copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.resultModel?.copied = false
        }
    }

    // MARK: Visibility

    func hideActionBar(removeMonitors: Bool = true) {
        closeAllPanels()
        if removeMonitors { removeDismissMonitors() }
    }

    func hideResult(removeMonitors: Bool = true) {
        closeAllPanels()
        if removeMonitors { removeDismissMonitors() }
    }

    func hideAll() {
        closeAllPanels()
        activeText = ""
        removeDismissMonitors()
    }

    // MARK: Dismiss on outside click or Escape

    /// While the animation margin exists, only accept mouse events when the
    /// pointer is actually over the visible glass. Everywhere else the panel
    /// becomes completely click-through, so buttons in the app below keep
    /// working from the very first frame of the animation.
    private func updateMousePassThrough() {
        let point = NSEvent.mouseLocation
        for case let panel as FloatingPanel in livePanels where panel.bleedActive {
            let hot = panel.visibleFrame.insetBy(dx: -6, dy: -6).contains(point)
            let shouldIgnore = !hot
            if panel.ignoresMouseEvents != shouldIgnore {
                panel.ignoresMouseEvents = shouldIgnore
            }
        }
    }

    private func installDismissMonitors() {
        if outsideMonitor == nil {
            outsideMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] _ in
                guard let self = self else { return }
                let point = NSEvent.mouseLocation
                for case let panel as FloatingPanel in self.livePanels {
                    if panel.visibleFrame.insetBy(dx: -6, dy: -6).contains(point) { return }
                }
                Diagnostics.log("outside click dismissed panels")
                DispatchQueue.main.async { self.hideAll() }
            }
        }

        if pointerMonitor == nil {
            pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
                DispatchQueue.main.async { self?.updateMousePassThrough() }
            }
        }

        if localPointerMonitor == nil {
            localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
                DispatchQueue.main.async { self?.updateMousePassThrough() }
                return event
            }
        }

        if escapeMonitor == nil {
            escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                guard event.keyCode == 53 else { return }
                DispatchQueue.main.async { self?.hideAll() }
            }
        }

        if localEscapeMonitor == nil {
            localEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                if event.keyCode == 53 {
                    DispatchQueue.main.async { self?.hideAll() }
                }
                return event
            }
        }
    }

    private func removeDismissMonitors() {
        if let monitor = outsideMonitor {
            NSEvent.removeMonitor(monitor)
            outsideMonitor = nil
        }
        if let monitor = escapeMonitor {
            NSEvent.removeMonitor(monitor)
            escapeMonitor = nil
        }
        if let monitor = localEscapeMonitor {
            NSEvent.removeMonitor(monitor)
            localEscapeMonitor = nil
        }
        if let monitor = pointerMonitor {
            NSEvent.removeMonitor(monitor)
            pointerMonitor = nil
        }
        if let monitor = localPointerMonitor {
            NSEvent.removeMonitor(monitor)
            localPointerMonitor = nil
        }
    }

    // MARK: Placement and entrance animation

    private func place(_ panel: NSPanel, size: NSSize, near point: NSPoint, gap: CGFloat = 14) {
        let bleed = FloatingPanel.animationBleed
        let outer = NSSize(width: size.width + bleed * 2, height: size.height + bleed * 2)
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Offset by the bleed so the visible content stays exactly where it was.
        var x = point.x - size.width / 2 - bleed
        var y = point.y - size.height - gap - bleed
        if y < visible.minY + 8 {
            y = point.y + gap - bleed
        }
        x = min(max(x, visible.minX + 8), visible.maxX - outer.width - 8)
        y = min(max(y, visible.minY + 8), visible.maxY - outer.height - 8)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    /// Liquid-style entrance: a damped spring with a slight overshoot, so the
    /// glass feels like it "plops" into place instead of linearly fading in.
    /// Both the compact action bar and the 16:9 window share this animation.
    private func animateIn(_ panel: FloatingPanel, compact: Bool) {
        // Scale the INNER content view. Its transparent margin absorbs the
        // overshoot, so nothing gets clipped by the window rectangle.
        guard let inner = panel.contentView?.subviews.first else { return }
        inner.wantsLayer = true
        guard let layer = inner.layer else { return }

        // During the overshoot the window is bigger than the glass. Start in
        // click-through mode; updateMousePassThrough re-enables interaction
        // as soon as the pointer is over the visible area.
        panel.ignoresMouseEvents = true
        updateMousePassThrough()

        let level = AppSettings.shared.animationLevel
        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = compact ? 0.70 : 0.84
        pop.toValue = 1.0
        pop.mass = 1.0
        pop.stiffness = AnimationSpeed.stiffness(for: level)
        pop.damping = AnimationSpeed.damping(for: level)
        pop.initialVelocity = 6
        pop.duration = pop.settlingDuration
        layer.add(pop, forKey: "gt.pop")

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = min(0.20, pop.settlingDuration * 0.30)
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "gt.fade")

        // Once the spring settles, shrink the window to precisely the visible
        // glass. From then on the hit area IS the panel - nothing outside it
        // can ever intercept a click meant for the app underneath.
        let settle = pop.settlingDuration
        DispatchQueue.main.asyncAfter(deadline: .now() + settle + 0.02) { [weak panel] in
            guard let panel = panel, panel.isVisible else { return }
            panel.tightenToContent()
            Diagnostics.log(String(
                format: "window tightened to %.0fx%.0f",
                panel.frame.width, panel.frame.height
            ))
        }

        Diagnostics.log("pop level=\(level) settling=\(String(format: "%.2f", pop.settlingDuration))s compact=\(compact)")
    }
}
