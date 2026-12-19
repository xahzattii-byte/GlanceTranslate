import AppKit
import SwiftUI
import ApplicationServices
import Darwin

@main
struct Bootstrap {
    /// NSApplication.delegate is weak; keep the delegate alive explicitly.
    static var retainedDelegate: AppDelegate?

    static func main() {
        // Read-only diagnostics: bundle path, accessibility grant, bundled dictionary.
        if CommandLine.arguments.contains("--status") {
            print("bundle: \(Bundle.main.bundlePath)")
            print("axTrusted(this process): \(AXIsProcessTrusted())")
            print("localDictionaryEntries: \(LocalDictionary.shared.entryCount)")
            print("note: when run from a terminal this can inherit the terminal's grant.")
            print("      Authoritative status for the running app is in \(Diagnostics.logPath)")
            exit(0)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, SelectionMonitorDelegate {
    private var statusItem: NSStatusItem!
    private var toggleItem: NSMenuItem!
    private var clipboardItem: NSMenuItem!
    private var onlineItem: NSMenuItem!
    private var compatItem: NSMenuItem!
    private var autoDismissItem: NSMenuItem!
    private var offlineItem: NSMenuItem!
    private var packItem: NSMenuItem!
    private var offlinePackState: OfflineTranslator.Availability?
    private var glassItems: [NSMenuItem] = []
    private var cardItems: [NSMenuItem] = []
    private var speedItems: [NSMenuItem] = []
    private var permissionItem: NSMenuItem!
    private var permissionWindow: NSWindow?
    private let monitor = SelectionMonitor.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        Diagnostics.log("launch pid=\(ProcessInfo.processInfo.processIdentifier) bundle=\(Bundle.main.bundlePath) ax=\(monitor.isTrusted) args=\(CommandLine.arguments.dropFirst().joined(separator: " "))")
        buildStatusMenu()
        refreshMenu()
        refreshOfflinePackState()

        // Warm the offline dictionary off the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            LocalDictionary.shared.warmUp()
        }

        // Pre-open the translation TLS connections so the first selection does
        // not pay for DNS + handshake on top of the request itself.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
            OnlineServices.shared.warmUp()
        }

        monitor.delegate = self
        Diagnostics.log("delegate assigned, calling monitor.start()")
        monitor.start()

        // Launch helpers for visual verification and quick previews.
        let arguments = CommandLine.arguments
        // Open the result window for an arbitrary word (handy for checking
        // the local -> online dictionary fallback).
        if let index = arguments.firstIndex(of: "--word"),
           index + 1 < arguments.count {
            let sample = arguments[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                PanelController.shared.openResult(text: sample)
            }
            return
        }
        if arguments.contains("--demo-stack") {
            // Regression check: three rapid selections must leave exactly one window.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                for index in 1...3 {
                    PanelController.shared.showActionBar(
                        text: "sample \(index)",
                        at: NSEvent.mouseLocation
                    )
                }
                Diagnostics.log("demo-stack: presented 3 action bars in a row")
            }
            return
        }
        if arguments.contains("--demo-bar") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                PanelController.shared.showActionBar(text: "armature", at: NSEvent.mouseLocation)
            }
            return
        }
        if arguments.contains("--demo-word") || arguments.contains("--demo-sentence") {
            let sample = arguments.contains("--demo-word")
                ? "armature"
                : "The armature of the motor needs regular inspection."
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                PanelController.shared.openResult(text: sample)
            }
            return
        }

        if !monitor.isTrusted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.showPermissionGuide()
            }
        }
    }

    // MARK: Menu bar

    private func buildStatusMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(
                systemSymbolName: "character.bubble.fill",
                accessibilityDescription: "划译"
            )
            button.image?.isTemplate = true
            button.toolTip = "划译 · 划词翻译"
        }

        let menu = NSMenu()
        menu.autoenablesItems = false

        let title = NSMenuItem(title: "划译 1.0 · 划词翻译", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(.separator())

        toggleItem = NSMenuItem(title: "暂停划词", action: #selector(toggleEnabled), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        clipboardItem = NSMenuItem(title: "剪贴板兜底（Cmd+C 后弹出）", action: #selector(toggleClipboard), keyEquivalent: "")
        clipboardItem.target = self
        menu.addItem(clipboardItem)

        onlineItem = NSMenuItem(title: "在线增强（音标 / 整句翻译）", action: #selector(toggleOnline), keyEquivalent: "")
        onlineItem.target = self
        menu.addItem(onlineItem)

        offlineItem = NSMenuItem(title: "离线翻译（系统）", action: #selector(toggleOffline), keyEquivalent: "")
        offlineItem.target = self
        menu.addItem(offlineItem)

        packItem = NSMenuItem(title: "离线语言包：检查中…", action: #selector(downloadOfflinePack), keyEquivalent: "")
        packItem.target = self
        menu.addItem(packItem)

        compatItem = NSMenuItem(title: "兼容模式（自动复制取词）", action: #selector(toggleCompat), keyEquivalent: "")
        compatItem.target = self
        menu.addItem(compatItem)

        autoDismissItem = NSMenuItem(
            title: "划词后自动消失（0.5 秒）",
            action: #selector(toggleAutoDismiss),
            keyEquivalent: ""
        )
        autoDismissItem.target = self
        menu.addItem(autoDismissItem)

        let glassRoot = NSMenuItem(title: "玻璃通透度", action: nil, keyEquivalent: "")
        let glassMenu = NSMenu()
        for level in GlassLevel.range {
            let item = NSMenuItem(
                title: GlassLevel.label(for: level),
                action: #selector(changeGlass(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = level
            glassMenu.addItem(item)
            glassItems.append(item)
        }
        glassRoot.submenu = glassMenu
        menu.addItem(glassRoot)

        let cardRoot = NSMenuItem(title: "内容区毛玻璃", action: nil, keyEquivalent: "")
        let cardMenu = NSMenu()
        for level in CardLevel.range {
            let item = NSMenuItem(
                title: CardLevel.label(for: level),
                action: #selector(changeCard(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = level
            cardMenu.addItem(item)
            cardItems.append(item)
        }
        cardRoot.submenu = cardMenu
        menu.addItem(cardRoot)

        let speedRoot = NSMenuItem(title: "弹出动画速度", action: nil, keyEquivalent: "")
        let speedMenu = NSMenu()
        for level in AnimationSpeed.range {
            let item = NSMenuItem(
                title: AnimationSpeed.label(for: level),
                action: #selector(changeSpeed(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = level
            speedMenu.addItem(item)
            speedItems.append(item)
        }
        speedRoot.submenu = speedMenu
        menu.addItem(speedRoot)

        menu.addItem(.separator())

        let wordDemo = NSMenuItem(title: "示例：单词模式", action: #selector(showWordDemo), keyEquivalent: "")
        wordDemo.target = self
        menu.addItem(wordDemo)

        let sentenceDemo = NSMenuItem(title: "示例：整句模式", action: #selector(showSentenceDemo), keyEquivalent: "")
        sentenceDemo.target = self
        menu.addItem(sentenceDemo)

        menu.addItem(.separator())

        permissionItem = NSMenuItem(title: "辅助功能：检查授权", action: #selector(checkPermission), keyEquivalent: "")
        permissionItem.target = self
        menu.addItem(permissionItem)

        let quit = NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
    }

    private func refreshMenu() {
        let settings = AppSettings.shared
        toggleItem.title = settings.isEnabled ? "暂停划词" : "恢复划词"
        clipboardItem.state = settings.clipboardFallback ? .on : .off
        onlineItem.state = settings.onlineEnhance ? .on : .off
        compatItem.state = settings.autoCopyFallback ? .on : .off
        autoDismissItem.state = settings.autoDismiss ? .on : .off
        offlineItem.state = settings.offlineTranslate ? .on : .off
        if OfflineLanguagePack.shared.isPreparing {
            packItem.title = "离线语言包：下载中…（约 465 MB）"
        } else if let state = offlinePackState {
            switch state {
            case .installed:
                packItem.title = "离线语言包：已安装"
            case .needsDownload:
                packItem.title = "离线语言包：点击下载（约 465 MB）"
            case .unsupported:
                packItem.title = "离线语言包：当前系统不支持"
            }
        } else {
            packItem.title = "离线语言包：检查中…"
        }
        for item in glassItems {
            item.state = item.tag == settings.glassLevel ? .on : .off
        }
        for item in cardItems {
            item.state = item.tag == settings.cardLevel ? .on : .off
        }
        for item in speedItems {
            item.state = item.tag == settings.animationLevel ? .on : .off
        }
        permissionItem.title = monitor.isTrusted
            ? "辅助功能：已授权"
            : "辅助功能：未授权（点击授权）"
    }

    // MARK: Menu actions

    @objc private func toggleEnabled() {
        AppSettings.shared.isEnabled.toggle()
        if !AppSettings.shared.isEnabled {
            PanelController.shared.hideAll()
        }
        refreshMenu()
    }

    @objc private func toggleClipboard() {
        AppSettings.shared.clipboardFallback.toggle()
        refreshMenu()
    }

    @objc private func toggleOnline() {
        AppSettings.shared.onlineEnhance.toggle()
        refreshMenu()
    }

    @objc private func toggleCompat() {
        AppSettings.shared.autoCopyFallback.toggle()
        Diagnostics.log("compat mode = \(AppSettings.shared.autoCopyFallback)")
        refreshMenu()
    }

    @objc private func toggleAutoDismiss() {
        AppSettings.shared.autoDismiss.toggle()
        if !AppSettings.shared.autoDismiss {
            PanelController.shared.cancelPendingAutoDismiss()
        }
        Diagnostics.log("auto dismiss = \(AppSettings.shared.autoDismiss)")
        refreshMenu()
    }

    @objc private func toggleOffline() {
        AppSettings.shared.offlineTranslate.toggle()
        Diagnostics.log("offline translate = \(AppSettings.shared.offlineTranslate)")
        refreshMenu()
    }

    @objc private func downloadOfflinePack() {
        guard offlinePackState != .installed else {
            refreshOfflinePackState()
            return
        }
        guard !OfflineLanguagePack.shared.isPreparing else { return }
        Diagnostics.log("offline pack download started")
        refreshMenu()
        OfflineLanguagePack.shared.prepare { [weak self] result in
            DispatchQueue.main.async {
                switch result {
                case .success:
                    Diagnostics.log("offline pack installed")
                case .failure(let error):
                    Diagnostics.log("offline pack prepare failed: \(error)")
                }
                self?.refreshOfflinePackState()
            }
        }
    }

    private func refreshOfflinePackState() {
        Task { @MainActor in
            let state = await OfflineTranslator.shared.availability()
            self.offlinePackState = state
            self.refreshMenu()
            Diagnostics.log("offline pack state = \(state)")
        }
    }

    @objc private func changeGlass(_ sender: NSMenuItem) {
        AppSettings.shared.glassLevel = sender.tag
        Diagnostics.log("glass level = \(sender.tag) alpha = \(AppSettings.shared.glassAlpha)")
        refreshMenu()
        previewAppearance()
    }

    @objc private func changeCard(_ sender: NSMenuItem) {
        AppSettings.shared.cardLevel = sender.tag
        Diagnostics.log("card level = \(sender.tag) alpha = \(AppSettings.shared.cardAlpha)")
        refreshMenu()
        previewAppearance()
    }

    @objc private func changeSpeed(_ sender: NSMenuItem) {
        AppSettings.shared.animationLevel = sender.tag
        Diagnostics.log("animation level = \(sender.tag)")
        refreshMenu()
        previewAppearance()
    }

    /// Re-open a sample window so the chosen glass / animation is visible at once.
    private func previewAppearance() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            PanelController.shared.openResult(text: "armature")
        }
    }

    @objc private func showWordDemo() {
        PanelController.shared.openResult(text: "armature")
    }

    @objc private func showSentenceDemo() {
        PanelController.shared.openResult(text: "The armature of the motor needs regular inspection.")
    }

    @objc private func checkPermission() {
        if monitor.isTrusted {
            refreshMenu()
            Diagnostics.log("permission check: already trusted (no modal dialog)")
        } else {
            monitor.requestPermission()
            showPermissionGuide()
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: Permission guide

    /// Non-modal on purpose: NSAlert.runModal() intercepts every click in other
    /// apps and produces the system "dong" beep until it is dismissed.
    private func showPermissionGuide() {
        Diagnostics.log("showing accessibility permission guide (non-modal)")
        if let existing = permissionWindow {
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let width: CGFloat = 460
        let height: CGFloat = 230
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "划译 · 需要辅助功能权限"
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.center()

        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let message = NSTextField(wrappingLabelWithString: """
        划译需要读取其他应用（Word、PDF、浏览器等）中选中的文字。

        请前往 系统设置 → 隐私与安全性 → 辅助功能，勾选「划译」。授权后自动生效，无需重启。若已勾选但无效，先关掉开关再打开，或用「−」移除后「＋」重新添加。

        未授权期间划词不会有任何反应，这是预期行为。
        """)
        message.frame = NSRect(x: 22, y: 68, width: width - 44, height: 145)
        message.font = NSFont.systemFont(ofSize: 12)
        message.textColor = .labelColor
        container.addSubview(message)

        let openButton = NSButton(
            title: "打开系统设置",
            target: self,
            action: #selector(openAccessibilitySettings)
        )
        openButton.frame = NSRect(x: width - 172, y: 18, width: 150, height: 32)
        openButton.bezelStyle = .rounded
        container.addSubview(openButton)

        let laterButton = NSButton(
            title: "稍后",
            target: self,
            action: #selector(closePermissionGuide)
        )
        laterButton.frame = NSRect(x: width - 254, y: 18, width: 74, height: 32)
        laterButton.bezelStyle = .rounded
        container.addSubview(laterButton)

        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        permissionWindow = window
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        closePermissionGuide()
    }

    @objc private func closePermissionGuide() {
        permissionWindow?.orderOut(nil)
        permissionWindow = nil
    }

    // MARK: SelectionMonitorDelegate

    func selectionMonitor(_ monitor: SelectionMonitor, didDetect text: String, at point: NSPoint) {
        PanelController.shared.showActionBar(text: text, at: point)
    }

    func selectionMonitorDidBecomeTrusted(_ monitor: SelectionMonitor) {
        refreshMenu()
        closePermissionGuide()
    }
}
