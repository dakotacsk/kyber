import AppKit
import KyberCore
import SwiftUI

/// Popover from the "sync" button: tap (any device) or mic (speakers only).
@MainActor
struct SyncChooser: View {
    let controller: KyberController
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            option("tap", detail: "any device, hearing aids too") { controller.startTapSync() }
            option("mic", detail: "speakers only · uses the mac's mic") { controller.startMicSync() }
        }
        .padding(8)
        .frame(width: 260)
        .background(Brand.cream)
    }

    private func option(_ title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button {
            done()
            action()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Brand.text(14, semibold: true)).foregroundStyle(Brand.ink)
                Text(detail).font(Brand.text(12)).foregroundStyle(Brand.muted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) sync, \(detail)")
    }
}

/// Covers the strips while a sync runs.
@MainActor
struct SyncPanel: View {
    let status: SyncStatus
    let controller: KyberController

    @State private var pressed = false
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: 18) {
            switch status.method {
            case .tap: tapContent
            case .mic: micContent
            }
            Button(action: controller.cancelSync) {
                Text("cancel")
                    .font(Brand.text(13, semibold: true))
                    .padding(.horizontal, 18)
                    .frame(height: 32)
                    .background(Capsule().fill(Color.white))
                    .overlay(Capsule().strokeBorder(Brand.line))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Brand.cream))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Brand.line))
        .onAppear(perform: installKeyMonitor)
        .onDisappear(perform: removeKeyMonitor)
    }

    // MARK: Tap

    @ViewBuilder
    private var tapContent: some View {
        let side = status.side ?? .a
        let sides = controller.sides
        VStack(spacing: 6) {
            Text("tap sync · \(side.index + 1) of \(sides.count)")
                .font(Brand.text(12, semibold: true))
                .foregroundStyle(Brand.muted)
            HStack(spacing: 8) {
                Text(side.letter)
                    .font(Brand.display(13))
                    .foregroundStyle(Brand.onAccent(side))
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Brand.accent(side)))
                Text(controller.name(for: side))
                    .font(Brand.text(15, semibold: true))
                    .lineLimit(1)
            }
        }
        HStack(spacing: 6) {
            ForEach(0..<status.total, id: \.self) { i in
                Circle()
                    .fill(i < status.step ? Brand.accent(side) : Brand.line)
                    .frame(width: 8, height: 8)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(status.step) of \(status.total) clicks")

        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Brand.accent(side).opacity(pressed ? 0.75 : 1))
            .overlay {
                VStack(spacing: 4) {
                    Text("tap").font(Brand.display(34)).tracking(-0.5)
                    Text("when you hear the click · or press space")
                        .font(Brand.text(12))
                        .opacity(0.85)
                }
                .foregroundStyle(Brand.onAccent(side))
            }
            .frame(maxWidth: 360)
            .frame(height: 170)
            .scaleEffect(pressed ? 0.985 : 1)
            // Count the tap on press, not release, so timing isn't padded by how long the click is held.
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !pressed else { return }
                    pressed = true
                    controller.tap()
                }
                .onEnded { _ in pressed = false })
            .accessibilityElement()
            .accessibilityLabel("tap when you hear the click")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { controller.tap() }

        Text("clicks come at random moments, from one device at a time")
            .font(Brand.text(12))
            .foregroundStyle(Brand.muted)
            .multilineTextAlignment(.center)
    }

    // MARK: Mic

    @ViewBuilder
    private var micContent: some View {
        Text("mic sync").font(Brand.text(12, semibold: true)).foregroundStyle(Brand.muted)
        ProgressView().controlSize(.large)
        Text(status.message.isEmpty ? "starting" : status.message)
            .font(Brand.text(15, semibold: true))
            .multilineTextAlignment(.center)
        Text("keep the room quiet · each speaker chirps in turn")
            .font(Brand.text(12))
            .foregroundStyle(Brand.muted)
    }

    // MARK: Keyboard

    /// Space taps while the panel is up, even when a text field had focus.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            guard event.keyCode == 49 else { return event }   // space
            let handled: Bool = MainActor.assumeIsolated {
                guard controller.sync?.method == .tap else { return false }
                if event.type == .keyDown, !event.isARepeat {
                    controller.tap()
                    pressed = true
                } else if event.type == .keyUp {
                    pressed = false
                }
                return true
            }
            return handled ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}
