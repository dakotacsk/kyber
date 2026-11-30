import AppKit
import KyberCore
import SwiftUI

@MainActor
struct MenuBarLabel: View {
    let controller: KyberController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let dot: NSColor?
        switch controller.state {
        case .playing, .test, .syncing: dot = NSColor(hex: 0x2FA866)
        case .degraded: dot = NSColor(hex: 0xF2A23A)
        case .error: dot = NSColor(hex: 0xE5483A)
        default: dot = controller.timingNotice.isEmpty ? nil : NSColor(hex: 0xF2A23A)
        }
        return Image(nsImage: Brand.menuIcon(dot: dot, idle: !controller.isRouting))
            .accessibilityLabel("kyber. \(StatusText(controller: controller).label)")
            .onAppear {
                // The menu bar label renders at launch, so it hands the window opener over.
                WindowOpener.openAction = openWindow
                WindowOpener.openOnLaunchIfNeeded()
            }
    }
}

@MainActor
struct MenuBarContent: View {
    let controller: KyberController

    var body: some View {
        let status = StatusText(controller: controller)
        Text(status.detail.isEmpty ? status.label : "\(status.label) · \(status.detail)")
        ForEach(controller.sides, id: \.self) { side in
            Text("\(side.letter)  \(controller.device(for: side)?.name ?? controller.memory(for: side)?.lastKnownName ?? "no speaker")")
        }
        Divider()
        Button(controller.isRouting ? "stop" : "play") { controller.toggleRun() }
            .disabled(!controller.isRouting && !controller.canStart)
        Button(controller.muteAll ? "unmute all" : "mute all") { controller.setMuteAll(!controller.muteAll) }
        Button(controller.testSecondsLeft == nil ? "test" : "stop test") { controller.toggleTest() }
            .disabled(controller.testSecondsLeft == nil && !controller.canStart)
        Button("sync…") { WindowOpener.open() }
            .disabled(!controller.canSync)
        if !controller.settings.setups.isEmpty {
            Menu("setups") {
                ForEach(controller.settings.setups) { setup in
                    Button {
                        controller.applySetup(setup.id)
                    } label: {
                        if setup.id == controller.currentSetup?.id { Label(setup.name, systemImage: "checkmark") }
                        else { Text(setup.name) }
                    }
                }
            }
            .disabled(controller.isSyncing)
        }
        Divider()
        Button("open kyber.") { WindowOpener.open() }
        Button("devices…") { WindowOpener.open("devices") }
        Button("copy diagnostics") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(controller.diagnosticsText(), forType: .string)
        }
        Divider()
        Button("quit") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
