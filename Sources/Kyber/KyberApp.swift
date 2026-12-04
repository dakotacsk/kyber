import AppKit
import KyberCore
import SwiftUI

@main
struct KyberApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("kyber.", id: "main") {
            MainWindowView(controller: appDelegate.controller)
                .fixedSize(horizontal: false, vertical: true)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)

        Window("kyber. devices", id: "devices") {
            DevicesView(controller: appDelegate.controller)
        }
        .defaultSize(width: 480, height: 720)
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            MenuBarContent(controller: appDelegate.controller)
        } label: {
            MenuBarLabel(controller: appDelegate.controller)
        }
        .menuBarExtraStyle(.menu)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let log = DiagnosticsLog()
    lazy var controller = KyberController(engine: SyncForgeEngineAdapter(), store: SettingsStore(),
                                          log: log, probe: SystemProcessProbe(),
                                          volumes: SystemDeviceVolume())

    override init() {
        super.init()
        Brand.registerFonts()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = controller
        WindowOpener.launchFinished = true
        WindowOpener.openOnLaunchIfNeeded()
        DebugSnapshot.scheduleIfRequested()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening kyber. again (Finder, Spotlight, `open`) while it runs brings the window back.
    /// Without this, a closed window could only be reopened from the menu bar icon, which the
    /// notch can hide when the menu bar is full.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        WindowOpener.open()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.shutdown()   // NFR-6: stop restores normal playback
    }
}

/// Brings the main window forward from the menu bar.
@MainActor
enum WindowOpener {
    static var openAction: OpenWindowAction?
    static var launchFinished = false
    private static var openedOnLaunch = false

    /// Shows the window once at launch, as soon as both the app and the opener are ready.
    static func openOnLaunchIfNeeded() {
        guard launchFinished, openAction != nil, !openedOnLaunch else { return }
        openedOnLaunch = true
        DispatchQueue.main.async { open() }
    }

    static func open(_ id: String = "main") {
        NSApp.activate(ignoringOtherApps: true)
        openAction?(id: id)   // creates the window or brings the existing one forward
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains(id) == true }) {
            window.makeKeyAndOrderFront(nil)
        }
    }
}

/// Development aid: `KYBER_SNAPSHOT=/path/to.png` writes a PNG of the main window a few seconds
/// after launch (`KYBER_SNAPSHOT_WINDOW=devices` for the devices window). Uses the app's own view
/// cache, so it needs no Screen Recording permission.
@MainActor
enum DebugSnapshot {
    static func scheduleIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["KYBER_SNAPSHOT"], !path.isEmpty else { return }
        let id = ProcessInfo.processInfo.environment["KYBER_SNAPSHOT_WINDOW"] ?? "main"
        if id != "main" { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { WindowOpener.open(id) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains(id) == true }),
                  let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }
}
