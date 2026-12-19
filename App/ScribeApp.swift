import AppKit
import SwiftUI

@main
struct ScribeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(model: delegate.model)
        } label: {
            Image("ScribeMark").accessibilityLabel("Scribe")
        }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel

    override init() {
        #if DEBUG
        if let dir = ScreenshotMode.directory {
            let model = ScreenshotMode.makeModel()
            self.model = model
            Task { await ScreenshotMode.run(model: model, to: dir) }
            return
        }
        if let dir = UITestingMode.directory {
            model = UITestingMode.makeModel(in: dir)
            return
        }
        #endif
        model = AppModel()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model.showWindow()
        return false
    }
}

/// AppKit manages the main window so menu actions can open it without SwiftUI's `openWindow`.
@MainActor
final class MainWindowController {
    private var window: NSWindow?

    func show(app: AppModel) {
        let window = window ?? makeWindow(app: app)
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow(app: AppModel) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("main")
        window.title = "Scribe"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentViewController = NSHostingController(rootView: MainView(app: app))
        window.contentMinSize = NSSize(width: 980, height: 600)
        window.center()
        window.setFrameAutosaveName("MainWindow")
        return window
    }
}
