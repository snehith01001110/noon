import AppKit
import ObjectiveC
import SwiftUI

/// Full screen around the camera (the user's request, November 19): macOS's own full
/// screen leaves the strip beside a built-in display's notch black and starts the window
/// below it. With Settings → Appearance's switch on, full screen on a display with a notch
/// is Noon's own: the window covers the whole display, its toolbar in the strip on both
/// sides of the notch, the menu bar and Dock hidden until the pointer reaches them. It stays
/// on the current desktop (no Space of its own, no Split View). A display without a notch,
/// or the switch off, keeps macOS's full screen.
@MainActor
final class NotchFullScreen {
    static let settingKey = "noon.fullScreen.aroundCamera"
    static let shared = NotchFullScreen()

    private struct Saved {
        let frame: NSRect
        let movable: Bool
        let options: NSApplication.PresentationOptions
        /// The display entered on, by number (an `NSScreen` object isn't kept across changes).
        let display: NSNumber?
    }
    private weak var window: NSWindow?
    private var saved: Saved?
    private var observers: [NSObjectProtocol] = []

    var isActive: Bool { saved != nil }

    /// The main window only: its full-screen requests (the green button, View → Enter Full
    /// Screen, ⌃⌘F, fn-F) reach `handles` first. Other windows keep macOS's full screen.
    func adopt(_ window: NSWindow) {
        guard self.window !== window else { return }
        if isActive { exit() }
        self.window = window
        WindowFullScreenHooks.install(on: window)
    }

    /// Whether a toggle on this window is Noon's: leaving Noon's full screen always is;
    /// entering is, with the switch on and the window on a display with a notch.
    func handles(_ window: NSWindow) -> Bool {
        guard window === self.window else { return false }
        if isActive { return true }
        return !window.styleMask.contains(.fullScreen)
            && UserDefaults.standard.bool(forKey: Self.settingKey)
            && (window.screen?.safeAreaInsets.top ?? 0) > 0
    }

    func toggle(_ window: NSWindow) {
        if isActive { exit() } else { enter(window) }
    }

    /// Keeps the frame AppKit would otherwise push below the menu bar, only on the display
    /// entered on: anywhere else (a closed lid, a new arrangement) AppKit places the window.
    func keepsFrame(of window: NSWindow, on screen: NSScreen? = nil) -> Bool {
        guard let saved, window === self.window, let display = saved.display,
              let screen = screen ?? window.screen else { return false }
        return Self.number(of: screen) == display
    }

    private static func number(of screen: NSScreen) -> NSNumber? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    }

    private func enter(_ window: NSWindow) {
        guard let screen = window.screen, let app = NSApp else { return }
        // Never written back with full screen's own options (AppKit refuses them from an app).
        let options = app.presentationOptions.subtracting([.fullScreen, .autoHideToolbar])
        saved = Saved(frame: window.frame, movable: window.isMovable, options: options, display: Self.number(of: screen))
        // The menu bar may only auto-hide together with the Dock.
        app.presentationOptions = app.presentationOptions.subtracting([.hideDock, .hideMenuBar])
            .union([.autoHideDock, .autoHideMenuBar])
        window.isMovable = false
        window.makeKeyAndOrderFront(nil)
        // After the presentation change has freed the menu bar's area.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.isActive else { return }
            window.setFrame(screen.frame, display: true)
        }
        let center = NotificationCenter.default
        observers = [
            // Another display, or the window closing: back to the window as it was.
            center.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { NotchFullScreen.shared.exit() }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { NotchFullScreen.shared.exit() }
            },
            // A resolution change: still the whole display; that display gone, or its notch: back.
            center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { NotchFullScreen.shared.refit() }
            },
        ]
    }

    private func refit() {
        guard isActive, let window else { return }
        guard let screen = window.screen, keepsFrame(of: window, on: screen), screen.safeAreaInsets.top > 0 else {
            exit(); return
        }
        window.setFrame(screen.frame, display: true)
    }

    /// Back to the window as it was; also on quit, so the saved frame is the window's own.
    func exit() {
        guard let saved else { return }
        self.saved = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        NSApp?.presentationOptions = saved.options
        guard let window else { return }
        window.isMovable = saved.movable
        // On a display that is still there (the one entered on may be gone).
        let screen = NSScreen.screens.first { $0.frame.intersects(saved.frame) } ?? window.screen ?? NSScreen.main
        window.setFrame(screen.map { window.constrainFrameRect(saved.frame, to: $0) } ?? saved.frame, display: true)
    }
}

/// Hands the main window to `NotchFullScreen` once it has one.
struct NotchFullScreenAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { AnchorView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class AnchorView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { NotchFullScreen.shared.adopt(window) }
        }
    }
}

/// SwiftUI owns the window's class, so its full-screen entry points are overridden on that
/// class at run time, each passing through to the previous implementation unless the
/// window is the adopted one (`NotchFullScreen.handles`). Installed once per class.
private enum WindowFullScreenHooks {
    @MainActor private static var installed: Set<ObjectIdentifier> = []

    @MainActor static func install(on window: NSWindow) {
        guard var cls: AnyClass = object_getClass(window) else { return }
        // Key-value observing's subclass is transient; hook the window's own class.
        while NSStringFromClass(cls).hasPrefix("NSKVONotifying_"), let parent = class_getSuperclass(cls) { cls = parent }
        guard installed.insert(ObjectIdentifier(cls)).inserted else { return }
        hookToggle(cls)
        hookConstrain(cls)
        hookValidate(cls)
    }

    /// Adds `imp` for `selector` on `cls` itself, replacing an implementation `cls` defines.
    private static func place(_ imp: IMP, for selector: Selector, on cls: AnyClass, like method: Method) {
        if !class_addMethod(cls, selector, imp, method_getTypeEncoding(method)) {
            method_setImplementation(method, imp)
        }
    }

    private static func hookToggle(_ cls: AnyClass) {
        let selector = #selector(NSWindow.toggleFullScreen(_:))
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        typealias Original = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (AnyObject, AnyObject?) -> Void = { object, sender in
            // AppKit calls these on the main thread.
            nonisolated(unsafe) let window = object as? NSWindow
            let ours = MainActor.assumeIsolated { () -> Bool in
                guard let window, NotchFullScreen.shared.handles(window) else { return false }
                NotchFullScreen.shared.toggle(window)
                return true
            }
            if !ours { original(object, selector, sender) }
        }
        place(imp_implementationWithBlock(block), for: selector, on: cls, like: method)
    }

    private static func hookConstrain(_ cls: AnyClass) {
        let selector = #selector(NSWindow.constrainFrameRect(_:to:))
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        typealias Original = @convention(c) (AnyObject, Selector, NSRect, NSScreen?) -> NSRect
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (AnyObject, NSRect, NSScreen?) -> NSRect = { object, rect, screen in
            nonisolated(unsafe) let window = object as? NSWindow
            nonisolated(unsafe) let target = screen
            let keep = MainActor.assumeIsolated { window.map { NotchFullScreen.shared.keepsFrame(of: $0, on: target) } ?? false }
            return keep ? rect : original(object, selector, rect, screen)
        }
        place(imp_implementationWithBlock(block), for: selector, on: cls, like: method)
    }

    /// View → "Exit Full Screen" while in Noon's full screen (AppKit names it from the
    /// window's own full-screen state).
    private static func hookValidate(_ cls: AnyClass) {
        let selector = NSSelectorFromString("validateMenuItem:")
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        typealias Original = @convention(c) (AnyObject, Selector, NSMenuItem) -> ObjCBool
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (AnyObject, NSMenuItem) -> ObjCBool = { object, item in
            let result = original(object, selector, item)
            if item.action == #selector(NSWindow.toggleFullScreen(_:)) {
                nonisolated(unsafe) let window = object as? NSWindow, item = item
                MainActor.assumeIsolated {
                    if let window, NotchFullScreen.shared.keepsFrame(of: window) { item.title = "Exit Full Screen" }
                }
            }
            return result
        }
        place(imp_implementationWithBlock(block), for: selector, on: cls, like: method)
    }
}
