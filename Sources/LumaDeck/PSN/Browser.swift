import AppKit

/// For a user-initiated sign-in only. PlayStation finishes on its own Remote
/// Play page, so the owner brings that address back, as in chiaki-ng. There's
/// no URL handler that could open the app or deliver a code from elsewhere.
/// Never log the address. Read the clipboard only when Paste is clicked.
@MainActor
final class PSNBrowser: NSObject, NSTextFieldDelegate {
    private let window: NSWindow
    private let launch: (URL) -> Bool
    private var alert: NSAlert?
    private var field: NSTextField?
    private var pending: CheckedContinuation<URL, Error>?
    private var timer: Task<Void, Never>?
    private var used = false

    init(window: NSWindow, launch: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.window = window
        self.launch = launch
    }

    /// Only an address that carries a sign-in code enables Set Up.
    nonisolated static func address(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed, encodingInvalidCharacters: false),
              (try? PSNAuthorization.code(in: url)) != nil else { return nil }
        return url
    }

    func open(_ url: URL) async throws -> URL {
        guard !used else { throw PSNProblem.inProgress }
        used = true
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard launch(url) else { throw PSNProblem.unavailable }
            return try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                present()
                timer = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(600))
                    if !Task.isCancelled { self?.cancel() }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    private func present() {
        let alert = NSAlert()
        alert.messageText = "Finish signing in to PlayStation"
        alert.informativeText = """
        Sign in on the page that opened in your browser. It ends on a blank page.

        Copy that page’s address from the browser. It starts with remoteplay.dl.playstation.net. Then paste it here.
        """
        let field = NSTextField(frame: NSRect(x: 0, y: 2, width: 300, height: 24))
        field.placeholderString = "Address of the blank page"
        field.setAccessibilityLabel("Sign-in address")
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingMiddle
        field.delegate = self
        let paste = NSButton(title: "Paste", target: self, action: #selector(pasteAddress))
        paste.frame = NSRect(x: 308, y: 0, width: 72, height: 28)
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 28))
        row.addSubview(field)
        row.addSubview(paste)
        alert.accessoryView = row
        alert.addButton(withTitle: "Set Up")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].isEnabled = false
        alert.window.initialFirstResponder = field
        self.alert = alert
        self.field = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, self.alert === alert else { return }
            if response == .alertFirstButtonReturn, let url = Self.address(field.stringValue) {
                self.finish(.success(url))
            } else {
                self.finish(.failure(.cancelled))
            }
        }
    }

    @objc private func pasteAddress() {
        guard let field, let text = NSPasteboard.general.string(forType: .string) else { return }
        field.stringValue = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(8192))
        update()
    }

    func controlTextDidChange(_ notification: Notification) { update() }

    private func update() {
        guard let alert, let field else { return }
        alert.buttons[0].isEnabled = Self.address(field.stringValue) != nil
    }

    private func cancel() {
        let current = alert
        finish(.failure(.cancelled))
        if let current { window.endSheet(current.window, returnCode: .cancel) }
    }

    private func finish(_ result: Result<URL, PSNProblem>) {
        guard let pending else { return }
        self.pending = nil
        timer?.cancel()
        timer = nil
        alert = nil
        field = nil
        pending.resume(with: result.mapError { $0 as Error })
    }
}
