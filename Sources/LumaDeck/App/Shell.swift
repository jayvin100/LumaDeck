import AppKit
import SwiftUI
import QuartzCore
import UniformTypeIdentifiers

/// The Metal view stays attached when the lobby or a sheet is visible.
/// When a pointer that moved over the video may be hidden again. A visible
/// pointer costs the fast display path, so it rests soon after it stops.
struct PointerRest {
    static let delay = 1.5
    private(set) var lastMove: Double?

    mutating func moved(at now: Double) { lastMove = now }
    mutating func clear() { lastMove = nil }
    /// Seconds until the pointer may hide. Nil when it has not moved since it last hid.
    func remaining(at now: Double) -> Double? { lastMove.map { max(0, $0 + Self.delay - now) } }
}

private final class VideoSurface: NSView {
    let metalLayer = CAMetalLayer()
    /// The pointer moved or was pressed over this view in the key window.
    var onPointer: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = metalLayer
        wantsLayer = true
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) { onPointer(); super.mouseMoved(with: event) }
    override func mouseEntered(with event: NSEvent) { onPointer(); super.mouseEntered(with: event) }
    override func mouseDown(with event: NSEvent) { onPointer(); super.mouseDown(with: event) }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func layout() { super.layout(); resizeSurface() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); resizeSurface() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); resizeSurface() }

    private func resizeSurface() {
        guard let window, bounds.width > 0, bounds.height > 0 else { return }
        let scale = window.backingScaleFactor
        let size = convertToBacking(bounds).integral.size
        guard scale != metalLayer.contentsScale || size != metalLayer.drawableSize else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = size
        CATransaction.commit()
    }
}

enum PSNLinkAction: Sendable {
    case link, linkAndConnect

    var title: String { self == .link ? "Link PS5" : "Link and Connect" }
    var detail: String {
        switch self {
        case .link: return "Choose the PS5 you paired at home. Linking won’t wake it."
        case .linkAndConnect: return "Choose the PS5 you paired at home. Connecting can wake this console."
        }
    }
}

/// Two fields and a file chooser for the owner's client values.
@MainActor
final class PSNClientForm: NSObject {
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 92))
    private let id = NSTextField(frame: NSRect(x: 0, y: 66, width: 380, height: 24))
    private let secret = NSSecureTextField(frame: NSRect(x: 0, y: 36, width: 380, height: 24))

    override init() {
        super.init()
        id.placeholderString = "Client ID"
        id.setAccessibilityLabel("Client ID")
        secret.placeholderString = "Client secret"
        secret.setAccessibilityLabel("Client secret")
        let choose = NSButton(title: "Choose psnaccountid.h…", target: self, action: #selector(chooseFile))
        choose.frame = NSRect(x: 0, y: 0, width: 200, height: 28)
        [id, secret, choose].forEach(view.addSubview)
    }

    var client: PSNClient? {
        PSNClient(id: PSNClient.clean(id.stringValue), secret: PSNClient.clean(secret.stringValue))
    }

    func fill(_ text: String) -> Bool {
        guard let client = PSNClient.parse(text) else { return false }
        id.stringValue = client.id
        secret.stringValue = client.secret
        return true
    }

    @objc private func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose psnaccountid.h"
        panel.message = "In PS5 Remote’s source, this file is in gui/include."
        panel.allowedContentTypes = [.cHeader, .plainText, .sourceCode]
        guard panel.runModal() == .OK, let url = panel.url,
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_048_576,
              let text = try? String(contentsOf: url, encoding: .utf8), fill(text) else { return NSSound.beep() }
    }
}

@MainActor
final class Shell: NSObject, NSWindowDelegate, NSMenuItemValidation {
    var onTrial: () -> Void = {}
    var onShowDiagnostics: () -> Void = {}
    var onConnect: () -> Void = {}
    var onCheckRouter: (() -> Void)?
    var onPSNSignIn: ((NSWindow, PSNLinkAction) -> Void)? {
        didSet {
            psnMenu?.isHidden = onPSNSignIn == nil
            if onPSNSignIn == nil { model.offerSignIn = false }
        }
    }
    var onForgetPSN: (() -> Void)?
    var onAway: ((URL?) -> Void)?
    var onPair: (String, String, String) -> Void = { _, _, _ in }
    var onDisconnect: () -> Void = {}
    var onQuit: () -> Void = {}
    var onReplay: (URL) -> Void = { _ in }
    var onLogin: (String) -> Void = { _ in }
    /// The display's EDR headroom changed. The renderer rolls highlights off to fit it.
    var onHeadroom: (Float) -> Void = { _ in }
    var headroom: Float { Float(window.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 0) }

    private let window: NSWindow
    private let surface: VideoSurface
    var layer: CAMetalLayer { surface.metalLayer }
    #if LUMADECK_LAB
    var labSurface: NSView { surface }
    #endif
    private let model = LobbyState()
    private let home: NSHostingView<Lobby>
    private let badge = NSTextField(labelWithString: "")
    private let overlay = NSTextField(labelWithString: "")
    private var measureItem: NSMenuItem?
    private var recordingItem: NSMenuItem?
    private var psnMenu: NSMenuItem?
    private var psnPicker: NSAlert?
    private var transitioning = false
    private var pendingFullscreen: Bool?
    private var pointerRest = PointerRest()
    private var pointerTimer: Timer?
    private var pointerShown = true
    var expectsPresentation: Bool {
        window.isVisible && window.occlusionState.contains(.visible) && !transitioning && videoVisible
    }
    private var videoVisible: Bool { home.isHidden }

    var displaySample: DisplaySample {
        DisplaySample(visible: expectsPresentation, fullscreen: window.styleMask.contains(.fullScreen),
                      active: NSApp.isActive, key: window.isKeyWindow, transitioning: transitioning,
                      overlay: !overlay.isHidden, badge: !badge.isHidden,
                      lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                      hdr: layer.wantsExtendedDynamicRangeContent,
                      headroom: window.screen.map { Double($0.maximumExtendedDynamicRangeColorComponentValue) },
                      pointer: pointerShown)
    }

    override init() {
        let frame = NSRect(x: 0, y: 0, width: 960, height: 540)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        surface = VideoSurface(frame: frame)
        home = NSHostingView(rootView: Lobby(model: model))
        super.init()
        window.title = "LumaDeck"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.backgroundColor = .black
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentMinSize = NSSize(width: 600, height: 396)
        window.collectionBehavior.insert(.fullScreenPrimary)
        let container = NSView(frame: frame)
        // Keep HUD layers above the layer-hosted Metal surface in full screen.
        container.wantsLayer = true
        window.contentView = container
        home.sizingOptions = []
        for view in [surface as NSView, home as NSView] {
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
        }
        overlay.wantsLayer = true
        overlay.layer?.zPosition = 1
        overlay.isHidden = true
        overlay.isSelectable = false
        overlay.textColor = .white
        overlay.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        overlay.drawsBackground = true
        overlay.backgroundColor = .black.withAlphaComponent(0.76)
        overlay.maximumNumberOfLines = 0
        overlay.lineBreakMode = .byWordWrapping
        overlay.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            overlay.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -16),
            overlay.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 15)
        ])
        badge.isHidden = true
        badge.wantsLayer = true
        badge.layer?.zPosition = 2
        badge.layer?.cornerRadius = 8
        badge.layer?.masksToBounds = true
        badge.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        badge.alignment = .center
        badge.cell?.usesSingleLineMode = true
        badge.textColor = .white
        badge.backgroundColor = NSColor(srgbRed: 0.04, green: 0.23, blue: 0.53, alpha: 0.97)
        badge.drawsBackground = true
        badge.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            badge.bottomAnchor.constraint(equalTo: container.safeAreaLayoutGuide.bottomAnchor, constant: -28)
        ])
        model.primary = { [weak self] in
            guard let self else { return }
            if self.model.busy { self.onDisconnect() }
            else if self.model.paired { self.onConnect() }
            else { self.pair() }
        }
        model.replay = { [weak self] in self?.openReplay() }
        model.signIn = { [weak self] in self?.acceptSignInOffer() }
        model.pair = { [weak self] in self?.onPair($0, $1, $2) }
        model.login = { [weak self] in self?.onLogin($0) }
        model.cancelLogin = { [weak self] in self?.onDisconnect() }
        surface.onPointer = { [weak self] in self?.pointerMoved() }
        installMenus()
        window.center()
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func screenChanged() { onHeadroom(headroom) }
    func windowDidChangeScreen(_ notification: Notification) { onHeadroom(headroom) }

    func show(passive: Bool = false) {
        if passive {
            window.orderFrontRegardless()
            return
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showVideo(fullscreen: Bool) {
        guard !videoVisible else { return }
        model.offerSignIn = false
        model.prompt = nil
        home.isHidden = true
        hidePointer()
        if fullscreen { requestFullscreen(true) }
    }

    /// Hidden until it next moves. Movement over the video starts the rest timer.
    private func hidePointer() {
        pointerRest.clear()
        pointerShown = false
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    private func pointerMoved() {
        guard videoVisible else { return }
        pointerShown = true
        pointerRest.moved(at: CACurrentMediaTime())
        armPointerTimer()
    }

    /// One timer at a time. It runs in the default mode only, so it waits while a menu tracks.
    private func armPointerTimer() {
        guard pointerTimer == nil, let wait = pointerRest.remaining(at: CACurrentMediaTime()) else { return }
        let timer = Timer(timeInterval: max(wait, 0.05), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerRested() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .default)
        pointerTimer = timer
    }

    private func pointerRested() {
        pointerTimer = nil
        guard videoVisible, let wait = pointerRest.remaining(at: CACurrentMediaTime()) else { return }
        if wait > 0 { armPointerTimer(); return }
        // Another app's window, the menu bar, a sheet or an inactive app keeps the pointer.
        guard pointerOverVideo else { pointerRest.clear(); return }
        hidePointer()
    }

    private var pointerOverVideo: Bool {
        guard NSApp.isActive, window.isKeyWindow, window.attachedSheet == nil, !transitioning else { return false }
        let point = NSEvent.mouseLocation
        guard NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == window.windowNumber else { return false }
        return surface.bounds.contains(surface.convert(window.convertPoint(fromScreen: point), from: nil))
    }

    func windowDidBecomeKey(_ notification: Notification) { pointerMoved() }

    func showHome(_ status: String, paired: Bool, busy: Bool, offerSignIn: Bool = false) {
        if videoVisible { requestFullscreen(false) }
        if videoVisible {
            pointerTimer?.invalidate()
            pointerTimer = nil
            pointerRest.clear()
            pointerShown = true
            NSCursor.setHiddenUntilMouseMoves(false)
        }
        home.isHidden = false
        model.status = status
        model.paired = paired
        model.busy = busy
        if !busy, model.prompt == .login { model.prompt = nil }
        model.offerSignIn = offerSignIn && paired && idle && onPSNSignIn != nil
    }

    var offersSignIn: Bool { model.offerSignIn }

    func askLogin() { model.prompt = .login }
    func dismissLogin() { if model.prompt == .login { model.prompt = nil } }
    func recordingStatus(_ title: String) {
        if recordingItem?.title != title { recordingItem?.title = title }
    }

    func trialBadge(_ text: String?) {
        badge.stringValue = text.map { "   " + $0 + "   " } ?? ""
        measureItem?.title = text ?? "Measure 60 Seconds of Playback"
        badge.isHidden = text == nil
    }
    var diagnosticsVisible: Bool { !overlay.isHidden }
    func diagnostics(_ text: String) { overlay.stringValue = text }
    func setController(_ present: Bool) { model.controller = present }

    // Closing the window and explicit Quit are intentionally separate actions.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model.prompt = nil
        onDisconnect()
        return true
    }

    private func requestFullscreen(_ enabled: Bool) {
        guard !transitioning else { pendingFullscreen = enabled; return }
        guard window.styleMask.contains(.fullScreen) != enabled else { return }
        transitioning = true
        window.toggleFullScreen(nil)
    }

    private func transitionEnded() {
        transitioning = false
        if let wanted = pendingFullscreen {
            pendingFullscreen = nil
            DispatchQueue.main.async { [weak self] in self?.requestFullscreen(wanted) }
        }
    }

    func windowWillEnterFullScreen(_ notification: Notification) { transitioning = true }
    func windowWillExitFullScreen(_ notification: Notification) { transitioning = true }
    func windowDidEnterFullScreen(_ notification: Notification) {
        if videoVisible { hidePointer() }
        transitionEnded()
    }
    func windowDidExitFullScreen(_ notification: Notification) { transitionEnded() }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { transitionEnded() }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { transitionEnded() }

    private func installMenus() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let submenu = NSMenu(title: title)
            let item = bar.addItem(withTitle: title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            return submenu
        }
        @discardableResult
        func action(_ menu: NSMenu, _ title: String, _ selector: Selector, _ key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.target = self
            return item
        }
        let app = menu("LumaDeck")
        app.addItem(withTitle: "About LumaDeck", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide LumaDeck", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        action(app, "Quit LumaDeck", #selector(quit), "q")
        let session = menu("Session")
        action(session, "Connect", #selector(connect), "k")
        action(session, "Away from Home…", #selector(awaySettings))
        psnMenu = action(session, "Sign In to PSN…", #selector(signInToPSN))
        psnMenu?.isHidden = true
        action(session, "Check Home Router…", #selector(checkRouter))
        action(session, "Pair PS5…", #selector(pair))
        action(session, "Open HEVC Replay…", #selector(openReplay), "o")
        session.addItem(.separator())
        action(session, "Disconnect and Leave Console On", #selector(disconnect), "d").keyEquivalentModifierMask = [.command, .shift]
        session.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = menu("Edit")
        for (label, key, selector) in [("Cut", "x", #selector(NSText.cut(_:))), ("Copy", "c", #selector(NSText.copy(_:))),
                                        ("Paste", "v", #selector(NSText.paste(_:))), ("Select All", "a", #selector(NSText.selectAll(_:)))] {
            edit.addItem(withTitle: label, action: selector, keyEquivalent: key)
        }
        let video = menu("Video")
        action(video, "Show Diagnostics", #selector(toggleDiagnostics(_:)), "i")
        recordingItem = video.addItem(withTitle: "Live playback statistics save automatically",
                                      action: nil, keyEquivalent: "")
        measureItem = action(video, "Measure 60 Seconds of Playback", #selector(measurePlayback), "b")
        video.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.command, .control]
        NSApp.mainMenu = bar
    }

    private var idle: Bool { !videoVisible && !model.busy && model.prompt == nil && window.attachedSheet == nil }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(measurePlayback): return videoVisible && badge.isHidden
        case #selector(connect): return idle && model.paired
        case #selector(awaySettings): return idle && model.paired && onAway != nil
        case #selector(signInToPSN): return idle && model.paired && onPSNSignIn != nil
        case #selector(checkRouter): return idle && onCheckRouter != nil
        case #selector(pair), #selector(openReplay): return idle
        case #selector(disconnect): return videoVisible || model.busy
        default: return true
        }
    }

    @objc private func measurePlayback() {
        guard videoVisible, badge.isHidden else { return }
        onTrial()
    }
    @objc private func quit() { onQuit() }
    @objc private func disconnect() { model.prompt = nil; onDisconnect() }
    @objc private func connect() { show(); onConnect() }
    @objc private func pair() { show(); model.prompt = .pair }
    @objc private func checkRouter() { if idle { onCheckRouter?() } }

    func routerExport() -> (url: URL, host: String)? {
        let panel = NSOpenPanel()
        panel.title = "Check Home Router"
        panel.prompt = "Check Router"
        panel.message = """
        Choose a fresh, dedicated WireGuard file or QR image. Revoke any shared peer first. This checks only the router and leaves your PS5 alone.

        If the export uses a shared address, enter your router’s public IPv6 address or DNS name below. Omit brackets and port.
        """
        panel.allowedContentTypes = [UTType(filenameExtension: "conf") ?? .data, .plainText, .png, .jpeg, .heic]
        let host = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
        host.placeholderString = "Optional router address or DNS name"
        host.setAccessibilityLabel("Optional router host")
        panel.accessoryView = host
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (url, host.stringValue)
    }

    @objc private func signInToPSN() {
        guard idle, model.paired else { return }
        onPSNSignIn?(window, .link)
    }

    func acceptSignInOffer() {
        guard idle, model.paired, model.offerSignIn else { return }
        model.offerSignIn = false
        onPSNSignIn?(window, .linkAndConnect)
    }

    func choosePS5(_ names: [String], action: PSNLinkAction) async -> Int? {
        guard !Task.isCancelled, !names.isEmpty, model.paired, model.busy,
              !videoVisible, window.attachedSheet == nil else { return nil }
        let alert = NSAlert()
        alert.messageText = "Link your paired PS5"
        alert.informativeText = action.detail
        let choices = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 28))
        choices.setAccessibilityLabel("PlayStation 5")
        choices.addItems(withTitles: names)
        alert.accessoryView = choices
        alert.addButton(withTitle: action.title)
        alert.addButton(withTitle: "Cancel")
        psnPicker = alert
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { [weak self] response in
                let accepted = self?.psnPicker === alert && response == .alertFirstButtonReturn
                if self?.psnPicker === alert { self?.psnPicker = nil }
                continuation.resume(returning: accepted ? choices.indexOfSelectedItem : nil)
            }
        }
    }

    /// The owner types the two client values or fills them from chiaki-ng's
    /// `psnaccountid.h`. Never echo them into a title, status or log.
    func askPSNClient() async -> PSNClient? {
        guard !Task.isCancelled, model.paired, model.busy, !videoVisible, window.attachedSheet == nil else { return nil }
        let alert = NSAlert()
        alert.messageText = "Set up PSN sign-in"
        alert.informativeText = """
        LumaDeck signs in to PlayStation the same way PS5 Remote does. It needs the two Remote Play client values from PS5 Remote’s source, in the file psnaccountid.h.

        Choose that file, or type the values. LumaDeck keeps them in Keychain on this Mac.
        """
        let form = PSNClientForm()
        alert.accessoryView = form.view
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        psnPicker = alert
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { [weak self] response in
                // The browser step presents the next sheet on this window.
                alert.window.orderOut(nil)
                let accepted = self?.psnPicker === alert && response == .alertFirstButtonReturn
                if self?.psnPicker === alert { self?.psnPicker = nil }
                continuation.resume(returning: accepted ? form.client : nil)
            }
        }
    }

    func dismissPSNSelection() {
        if let alert = psnPicker {
            psnPicker = nil
            window.endSheet(alert.window, returnCode: .cancel)
        }
    }

    func awayOptions() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Away from Home"
        guard onPSNSignIn != nil else {
            alert.informativeText = """
            This launch can’t sign in to PlayStation Network for away play. Your paired PS5 still connects directly at home.

            If you already have a home VPN, you can set it up separately.
            """
            alert.addButton(withTitle: "Done")
            alert.addButton(withTitle: "Home Router…")
            return alert
        }
        alert.informativeText = """
        Sign in once to link your PS5. Connect checks your local network first, then tries PlayStation Network when you’re away.

        Forgetting the sign-in also removes the client values you entered.
        """
        alert.addButton(withTitle: "Sign In to PSN…")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Home Router…")
        alert.addButton(withTitle: "Forget PSN Sign-In…")
        return alert
    }

    @objc private func awaySettings() {
        guard idle, model.paired, onAway != nil else { return }
        show()
        let hasPSN = onPSNSignIn != nil
        let alert = awayOptions()
        alert.beginSheetModal(for: window) { [weak self] response in
            // This sheet stays attached until the handler returns.
            alert.window.orderOut(nil)
            guard let self, !self.model.busy, !self.videoVisible, self.model.paired else { return }
            guard hasPSN else {
                if response == .alertSecondButtonReturn { DispatchQueue.main.async { [weak self] in self?.routerSettings() } }
                return
            }
            switch response {
            case .alertFirstButtonReturn: DispatchQueue.main.async { [weak self] in self?.signInToPSN() }
            case .alertThirdButtonReturn: DispatchQueue.main.async { [weak self] in self?.routerSettings() }
            case NSApplication.ModalResponse(rawValue: 1003):
                let confirm = NSAlert()
                confirm.messageText = "Forget this PSN sign-in?"
                confirm.informativeText = "This removes PlayStation access from LumaDeck on this Mac. Your local pairing and home router settings stay unchanged."
                confirm.addButton(withTitle: "Cancel")
                confirm.addButton(withTitle: "Forget")
                confirm.beginSheetModal(for: self.window) { [weak self] choice in
                    if choice == .alertSecondButtonReturn { self?.onForgetPSN?() }
                }
            default: break
            }
        }
    }

    private func routerSettings() {
        guard idle, model.paired, onAway != nil else { return }
        show()
        let alert = NSAlert()
        alert.messageText = "Home Router"
        alert.informativeText = """
        WireGuard is an optional connection to a reachable home router. LumaDeck checks for your PS5 nearby first.

        Import a dedicated WireGuard file or QR image from your router. LumaDeck saves it in Keychain on this Mac and uses it only for this PS5. Importing replaces any previous home connection.
        """
        alert.addButton(withTitle: "Import…")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Remove Connection…")
        alert.beginSheetModal(for: window) { [weak self] choice in
            guard let self, self.model.paired, !self.model.busy, !self.videoVisible else { return }
            switch choice {
            case .alertFirstButtonReturn:
                let panel = NSOpenPanel()
                panel.title = "Import Home Connection"
                panel.message = "Select a WireGuard configuration (.conf) or an image of its QR code."
                panel.allowedContentTypes = [UTType(filenameExtension: "conf") ?? .data, .plainText, .png, .jpeg, .heic]
                panel.beginSheetModal(for: self.window) { [weak self] result in
                    guard result == .OK, let url = panel.url else { return }
                    self?.onAway?(url)
                }
            case .alertThirdButtonReturn:
                let confirm = NSAlert()
                confirm.messageText = "Remove the home connection from this Mac?"
                confirm.informativeText = "Your local PS5 pairing and router settings will stay the same."
                confirm.addButton(withTitle: "Cancel")
                confirm.addButton(withTitle: "Remove")
                confirm.beginSheetModal(for: self.window) { [weak self] response in
                    if response == .alertSecondButtonReturn { self?.onAway?(nil) }
                }
            default: break
            }
        }
    }

    @objc private func toggleDiagnostics(_ sender: NSMenuItem) {
        overlay.isHidden.toggle()
        if diagnosticsVisible { onShowDiagnostics() }
        sender.title = overlay.isHidden ? "Show Diagnostics" : "Hide Diagnostics"
    }

    @objc private func openReplay() {
        guard idle else { return }
        show()
        let panel = NSOpenPanel()
        panel.title = "Open HEVC Replay"
        panel.message = "Choose a raw Annex B video stream for offline playback."
        panel.allowedContentTypes = ["hevc", "h265"].compactMap { UTType(filenameExtension: $0) }
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let url = panel.url, let self, !self.videoVisible, !self.model.busy else { return }
            self.onReplay(url)
        }
    }
}

private enum Prompt: String, Identifiable {
    case pair, login
    var id: String { rawValue }
}

@MainActor
private final class LobbyState: ObservableObject {
    @Published var status = ""
    @Published var paired = false
    @Published var busy = false
    @Published var controller = false
    @Published var offerSignIn = false
    @Published var prompt: Prompt?
    var primary = {}
    var replay = {}
    var signIn = {}
    var pair: (String, String, String) -> Void = { _, _, _ in }
    var login: (String) -> Void = { _ in }
    var cancelLogin = {}
}

private struct Lobby: View {
    @ObservedObject var model: LobbyState

    var body: some View {
        ZStack {
            Color(red: 0.035, green: 0.055, blue: 0.09)
            RadialGradient(colors: [Color(red: 0.085, green: 0.18, blue: 0.28), .clear],
                           center: UnitPoint(x: 0.5, y: 0.12), startRadius: 0, endRadius: 414)
            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 94, height: 94).accessibilityHidden(true)
                Text("LumaDeck").font(.system(size: 34, weight: .semibold)).tracking(-1.2)
                HStack(spacing: 8) {
                    if model.busy { ProgressView().controlSize(.small) }
                    Text(model.status)
                        .multilineTextAlignment(.center)
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: 430, minHeight: 36)
                HStack(spacing: 12) {
                    Button(action: model.primary) {
                        Text(model.busy ? "Cancel" : model.paired ? "Connect" : "Pair PS5…")
                            .frame(minWidth: 126)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.28, green: 0.82, blue: 0.91))
                    .foregroundStyle(.black)
                    .keyboardShortcut(.defaultAction)
                    if model.offerSignIn {
                        Button("Sign In to PSN…", action: model.signIn)
                            .help("Link your PS5 without starting a Remote Play session.")
                    }
                }
                .controlSize(.large)
            }
            .padding(.bottom, 24)
            VStack {
                Spacer()
                HStack {
                    Label(model.controller ? "Controller connected" : "No controller",
                          systemImage: model.controller ? "gamecontroller.fill" : "gamecontroller")
                        .foregroundStyle(model.controller ? Color.mint : .secondary)
                    Spacer()
                    Button(action: model.replay) { Label("Open replay…", systemImage: "film") }
                        .buttonStyle(.plain)
                        .disabled(model.busy)
                        .help("Play a raw HEVC file offline (⌘O)")
                }
                .font(.callout)
                .padding(24)
            }
        }
        .sheet(item: $model.prompt) { prompt in
            AccessSheet(model: model, prompt: prompt)
                .interactiveDismissDisabled()
        }
    }
}

private struct AccessSheet: View {
    @ObservedObject var model: LobbyState
    let prompt: Prompt
    @State private var host = ""
    @State private var account = ""
    @State private var code = ""
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(prompt == .pair ? "Pair your PS5" : "Sign in to your PS5").font(.title2.bold())
            if prompt == .pair {
                Text("On your PS5, open Settings → System → Remote Play → Link Device. Use the code shown there.")
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
                field("Console address", "Private IPv4 address", $host)
                field("PSN account ID", "Base64 account ID", $account)
                field("Linking code", "8 digits", $code)
            } else {
                field("Console login PIN", "4 digits", $code)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { clear(); if prompt == .login { model.cancelLogin() } }
                    .keyboardShortcut(.cancelAction)
                Button(prompt == .pair ? "Pair" : "Sign In", action: submit)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 420)
    }

    private func field(_ title: String, _ hint: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.callout.weight(.medium))
            SecureField(hint, text: value).accessibilityLabel(title)
        }
    }

    private func clear() {
        host = ""
        account = ""
        code = ""
        error = ""
        model.prompt = nil
    }

    private func submit() {
        let digits = code.filter { !$0.isWhitespace }
        let count = prompt == .pair ? 8 : 4
        guard digits.utf8.count == count, digits.utf8.allSatisfy({ (48...57).contains($0) }) else {
            error = "Enter a \(count)-digit code."
            return
        }
        if prompt == .login {
            clear()
            model.login(digits)
            return
        }
        let address = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { error = "Enter your console’s private address."; return }
        guard Data(base64Encoded: id)?.count == 8 else {
            error = "Enter the Base64 ID for your PSN account."
            return
        }
        clear()
        model.pair(address, id, digits)
    }
}
