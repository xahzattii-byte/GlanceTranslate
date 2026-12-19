import Foundation
import CoreGraphics

/// 8 stops of outer glass transparency. Level 1 is the most see-through.
enum GlassLevel {
    static let range = 1...8
    static let `default` = 3

    static func clamped(_ level: Int) -> Int {
        min(max(level, range.lowerBound), range.upperBound)
    }

    /// Opacity of the standalone system glass LAYER. The SwiftUI content and
    /// the GlassRim optics live in a separate sibling layer that is never
    /// faded, so edge thickness / dispersion survive while the centre really
    /// does become see-through. Level 1 is a genuinely thin, clear glass.
    static func alpha(for level: Int) -> CGFloat {
        0.18 + CGFloat(clamped(level) - 1) * 0.115
    }

    static func label(for level: Int) -> String {
        let names = ["极通透", "通透", "较通透", "标准", "柔和", "偏实", "较实", "最实"]
        return "档 \(clamped(level)) · \(names[clamped(level) - 1])"
    }
}

/// 8 stops for the frosted info card. Level 1 is the most translucent.
/// Independent from GlassLevel: the outer glass and the info card can be tuned separately.
enum CardLevel {
    static let range = 1...8
    static let `default` = 4

    static func clamped(_ level: Int) -> Int {
        min(max(level, range.lowerBound), range.upperBound)
    }

    /// Alpha of the tint sitting on top of the blur layer.
    static func alpha(for level: Int) -> CGFloat {
        0.16 + CGFloat(clamped(level) - 1) * 0.095
    }

    static func label(for level: Int) -> String {
        let names = ["极通透", "通透", "较通透", "标准", "柔和", "偏实", "较实", "最实"]
        return "档 \(clamped(level)) · \(names[clamped(level) - 1])"
    }
}

/// 6 stops for the springy "liquid" entrance animation. Level 6 is fastest.
enum AnimationSpeed {
    static let range = 1...6
    static let `default` = 4

    static func clamped(_ level: Int) -> Int {
        min(max(level, range.lowerBound), range.upperBound)
    }

    static func stiffness(for level: Int) -> CGFloat {
        let values: [CGFloat] = [140, 190, 250, 320, 420, 560]
        return values[clamped(level) - 1]
    }

    /// Spring settling time is governed mostly by damping, while stiffness
    /// controls the bounce frequency. Larger damping = quicker, tighter pop.
    static func damping(for level: Int) -> CGFloat {
        let values: [CGFloat] = [12, 14, 17, 20, 25, 30]
        return values[clamped(level) - 1]
    }

    static func label(for level: Int) -> String {
        let names = ["舒缓", "柔和", "偏慢", "标准", "轻快", "极速"]
        return "档 \(clamped(level)) · \(names[clamped(level) - 1])"
    }
}

final class AppSettings {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard
    private enum Key {
        static let enabled = "gt.enabled"
        static let clipboardFallback = "gt.clipboardFallback"
        static let onlineEnhance = "gt.onlineEnhance"
        static let autoCopyFallback = "gt.autoCopyFallback"
        static let glassLevel = "gt.glassLevel"
        static let cardLevel = "gt.cardLevel"
        static let animationLevel = "gt.animationLevel"
        static let autoDismiss = "gt.autoDismiss"
        static let offlineTranslate = "gt.offlineTranslate"
    }

    /// Idle time before the action bar takes itself off screen.
    static let autoDismissDelay: TimeInterval = 0.5

    /// How often the hover hold is re-checked. Also the grace period after
    /// the pointer leaves the bar before it is taken away.
    static let autoDismissRecheck: TimeInterval = 0.3

    private init() {
        defaults.register(defaults: [
            Key.enabled: true,
            Key.clipboardFallback: false,
            Key.onlineEnhance: true,
            Key.autoCopyFallback: true,
            Key.glassLevel: GlassLevel.default,
            Key.cardLevel: CardLevel.default,
            Key.animationLevel: AnimationSpeed.default,
            Key.autoDismiss: true,
            Key.offlineTranslate: true
        ])
    }

    var isEnabled: Bool {
        get { defaults.bool(forKey: Key.enabled) }
        set { defaults.set(newValue, forKey: Key.enabled) }
    }

    /// Watch the pasteboard and show the action bar after a manual Cmd+C.
    /// Off by default to avoid popping up on unrelated copies.
    var clipboardFallback: Bool {
        get { defaults.bool(forKey: Key.clipboardFallback) }
        set {
            defaults.set(newValue, forKey: Key.clipboardFallback)
            SelectionMonitor.shared.setClipboardFallback(newValue)
        }
    }

    /// Allow online lookups for modern UK/US phonetics and sentence translation.
    /// The offline dictionary always works even when this is off.
    var onlineEnhance: Bool {
        get { defaults.bool(forKey: Key.onlineEnhance) }
        set { defaults.set(newValue, forKey: Key.onlineEnhance) }
    }

    /// Prefer the system's on-device translator for sentence translation; the
    /// network providers only take over when the language pack is missing or
    /// the on-device model refuses. Fully offline once the pack is installed.
    var offlineTranslate: Bool {
        get { defaults.bool(forKey: Key.offlineTranslate) }
        set { defaults.set(newValue, forKey: Key.offlineTranslate) }
    }

    /// When Accessibility cannot expose the selection (Word, XMind, Electron...),
    /// simulate Cmd+C in the frontmost app, read the pasteboard, then restore it.
    var autoCopyFallback: Bool {
        get { defaults.bool(forKey: Key.autoCopyFallback) }
        set { defaults.set(newValue, forKey: Key.autoCopyFallback) }
    }

    var glassLevel: Int {
        get { GlassLevel.clamped(defaults.integer(forKey: Key.glassLevel)) }
        set { defaults.set(GlassLevel.clamped(newValue), forKey: Key.glassLevel) }
    }

    var glassAlpha: CGFloat {
        GlassLevel.alpha(for: glassLevel)
    }

    var cardLevel: Int {
        get { CardLevel.clamped(defaults.integer(forKey: Key.cardLevel)) }
        set { defaults.set(CardLevel.clamped(newValue), forKey: Key.cardLevel) }
    }

    var cardAlpha: CGFloat {
        CardLevel.alpha(for: cardLevel)
    }

    var animationLevel: Int {
        get { AnimationSpeed.clamped(defaults.integer(forKey: Key.animationLevel)) }
        set { defaults.set(AnimationSpeed.clamped(newValue), forKey: Key.animationLevel) }
    }

    /// Let the three-button action bar dismiss itself when it is ignored.
    /// The result window is never auto-dismissed - only the small bar.
    var autoDismiss: Bool {
        get { defaults.bool(forKey: Key.autoDismiss) }
        set { defaults.set(newValue, forKey: Key.autoDismiss) }
    }
}
