import SwiftUI
import AppKit

@MainActor
enum AppWindowLifetime {
    private static let mainWindows = NSHashTable<NSWindow>.weakObjects()
    private static weak var settingsWindow: NSWindow?
    private static weak var libraryWindow: NSWindow?
    static var hasLibraryWindow: Bool { libraryWindow != nil }
    static func isSettingsWindow(_ window: NSWindow) -> Bool { window === settingsWindow }
    static var isLibraryMiniaturized: Bool { libraryWindow?.isMiniaturized == true }
    private static var closeObserver: NSObjectProtocol?

    static func returnToLibrary(openIfMissing: () -> Void) {
        guard let libraryWindow else { openIfMissing(); return }
        // Raising an existing normal or zoomed window must not restore a minimized one.
        guard !libraryWindow.isMiniaturized else { return }
        libraryWindow.makeKeyAndOrderFront(nil)
    }

    static func libraryMinimizationRestorer() -> (() -> Void)? {
        guard let window = libraryWindow, window.isMiniaturized else { return nil }
        return { [weak window] in
            guard let window, window === libraryWindow, !window.isMiniaturized else { return }
            window.miniaturize(nil)
        }
    }

    static func registerMainWindow(_ window: NSWindow, isLibrary: Bool = false) {
        observeClosing()
        mainWindows.add(window)
        if isLibrary { libraryWindow = window }
    }

    static func registerSettingsWindow(_ window: NSWindow) {
        observeClosing()
        settingsWindow = window
        closeOrphanedSettings()
    }

    private static func observeClosing() {
        guard closeObserver == nil else { return }
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { notification in
            MainActor.assumeIsolated {
                guard let window = notification.object as? NSWindow else { return }
                if window === settingsWindow { settingsWindow = nil }
                if window === libraryWindow { libraryWindow = nil }
                guard mainWindows.contains(window) else { return }
                mainWindows.remove(window)
                closeOrphanedSettings()
            }
        }
    }

    private static func closeOrphanedSettings() {
        // Allow an opening replacement window to register in this event cycle.
        DispatchQueue.main.async {
            guard mainWindows.allObjects.isEmpty else { return }
            settingsWindow?.close()
        }
    }
}

struct MainWindowLifetime: NSViewRepresentable {
    var isLibrary = false
    var onClose: (() -> Void)?

    func makeNSView(context: Context) -> LifetimeView {
        let view = LifetimeView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: LifetimeView, context: Context) {
        view.isLibrary = isLibrary
        view.onClose = onClose
    }

    final class LifetimeView: NSView {
        var isLibrary = false
        var onClose: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            if let window {
                AppWindowLifetime.registerMainWindow(window, isLibrary: isLibrary)
                NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification, object: window)
                NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: window)
            }
        }

        @objc private func windowBecameKey(_ notification: Notification) {
            if let window { AppWindowLifetime.registerMainWindow(window, isLibrary: isLibrary) }
        }

        @objc private func windowWillClose(_ notification: Notification) {
            guard let onClose else { return }
            DispatchQueue.main.async(execute: onClose)
        }
    }
}

/// Settings scenes retain a preferences-window toolbar style unless configured on their NSWindow.
struct SettingsWindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> ChromeView { ChromeView() }
    func updateNSView(_ view: ChromeView, context: Context) { view.configure() }
    final class ChromeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didUpdateNotification, object: nil)
            if let window {
                AppWindowLifetime.registerSettingsWindow(window)
                NotificationCenter.default.addObserver(self, selector: #selector(restoreResizeHandles), name: NSWindow.didUpdateNotification, object: window)
                NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification, object: window)
            }
            configure(fitToScreen: true)
        }
        // Settings can reset its style after becoming key, when the first
        // preference pane has laid out. Respect SwiftUI's minimum content size.
        @objc private func restoreResizeHandles() {
            guard let window, !window.styleMask.contains(.resizable) else { return }
            window.styleMask.insert(.resizable)
        }
        @objc private func windowBecameKey(_ notification: Notification) {
            if let window { AppWindowLifetime.registerSettingsWindow(window) }
            configure(fitToScreen: true)
        }
        func configure(fitToScreen: Bool = false) {
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window else { return }
                window.toolbarStyle = .unifiedCompact
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                // SwiftUI Settings may omit the resize handles even when the
                // scene permits a range of sizes. Keep the form's native minimum.
                window.styleMask.insert([.fullSizeContentView, .resizable])
                guard fitToScreen, let screen = window.screen ?? NSScreen.main else { return }
                let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
                var frame = window.frame
                frame.size.width = min(frame.width, visible.width)
                frame.size.height = min(frame.height, visible.height)
                frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
                frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
                if frame != window.frame { window.setFrame(frame, display: true) }
            }
        }
    }
}

private struct SmoothPresentationModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .opacity(reduceMotion || isVisible ? 1 : 0)
            .scaleEffect(reduceMotion || isVisible ? 1 : 0.985)
            .offset(y: reduceMotion || isVisible ? 0 : 6)
            .onAppear {
                guard !reduceMotion else {
                    isVisible = true
                    return
                }
                withAnimation(.smooth(duration: 0.22)) {
                    isVisible = true
                }
            }
            .onDisappear {
                isVisible = false
            }
    }
}

extension View {
    func smoothPresentation() -> some View {
        modifier(SmoothPresentationModifier())
    }
}
