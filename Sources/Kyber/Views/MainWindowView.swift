import AppKit
import KyberCore
import SwiftUI

@MainActor
struct MainWindowView: View {
    let controller: KyberController
    @Environment(\.openWindow) private var openWindow
    @State private var choosingSync = false

    static let stripWidth: CGFloat = 218
    /// 480 pt for two strips; each extra strip adds its width plus a gap.
    static func width(for slots: Int) -> CGFloat { 32 + CGFloat(slots) * stripWidth + CGFloat(slots - 1) * 12 }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let banner = currentBanner {
                BannerView(banner: banner, controller: controller)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            }
            HStack(alignment: .top, spacing: 12) {
                ForEach(controller.sides, id: \.self) { side in
                    ChannelStripView(side: side, controller: controller)
                        .frame(width: MainWindowView.stripWidth)
                }
            }
            .padding(.horizontal, 16)
            .overlay {
                if let sync = controller.sync {
                    SyncPanel(status: sync, controller: controller)
                        .padding(.horizontal, 16)
                }
            }
            footer
        }
        .frame(width: MainWindowView.width(for: controller.sides.count))
        .background(Brand.cream)
        .foregroundStyle(Brand.ink)
        .onAppear { WindowOpener.openAction = openWindow }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 16) {
            if let logo = Brand.logo {
                Image(nsImage: logo)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .accessibilityLabel("kyber. icon")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("kyber.")
                    .font(Brand.display(28))
                    .tracking(-0.5)
                    .foregroundStyle(Brand.orange)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    Circle().fill(status.lamp).frame(width: 7, height: 7)
                    Text(status.label).font(Brand.text(13, semibold: true))
                    if !status.detail.isEmpty {
                        Text(status.detail).font(Brand.text(13)).foregroundStyle(Brand.muted)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
            SetupsMenu(controller: controller)
            TransportButton(controller: controller)
        }
        .frame(height: 76)
        .padding(.horizontal, 20)
        .padding(.top, 22)   // room for the window buttons (hidden title bar)
    }

    private var status: StatusText { StatusText(controller: controller) }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                modeButton(.stereo)
                modeButton(.mono)
            }
            .padding(3)
            .background(Capsule().fill(Brand.sand))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("channel mode")

            let testing = controller.testSecondsLeft != nil
            Button(action: controller.toggleTest) {
                Text(testing ? "stop · \(controller.testSecondsLeft ?? 0)" : "test")
                    .font(Brand.text(13, semibold: true))
                    .monospacedDigit()
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .foregroundStyle(testing ? .white : Brand.ink)
                    .background(Capsule().fill(testing ? Brand.cobalt : .white))
                    .overlay(Capsule().strokeBorder(testing ? Brand.cobalt : Brand.line))
            }
            .buttonStyle(.plain)
            .disabled(!testing && !controller.canStart || controller.isSyncing)
            .opacity(!testing && !controller.canStart || controller.isSyncing ? 0.4 : 1)
            .accessibilityLabel(testing ? "stop test sound" : "play test sound")

            Button { choosingSync.toggle() } label: {
                footerPill("sync", filled: controller.isSyncing)
            }
            .buttonStyle(.plain)
            .disabled(!controller.canSync)
            .opacity(controller.canSync || controller.isSyncing ? 1 : 0.4)
            .help(controller.canSync ? "measure each device and set the delays" : (controller.notReadyReason ?? ""))
            .popover(isPresented: $choosingSync, arrowEdge: .top) {
                SyncChooser(controller: controller) { choosingSync = false }
            }

            Spacer(minLength: 0)
            if controller.settings.canAddSlot {
                Button(action: controller.addSpeaker) {
                    HStack(spacing: 5) {
                        Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                        Text("speaker").font(Brand.text(13, semibold: true))
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .foregroundStyle(Brand.ink)
                    .overlay(Capsule().strokeBorder(Brand.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                }
                .buttonStyle(.plain)
                .disabled(controller.isSyncing)
                .accessibilityLabel("add speaker \(Side.allCases[controller.sides.count].letter)")
            }
        }
        .frame(height: 64)
        .padding(.horizontal, 20)
    }

    private func footerPill(_ title: String, filled: Bool) -> some View {
        Text(title)
            .font(Brand.text(13, semibold: true))
            .padding(.horizontal, 16)
            .frame(height: 34)
            .foregroundStyle(filled ? .white : Brand.ink)
            .background(Capsule().fill(filled ? Brand.cobalt : .white))
            .overlay(Capsule().strokeBorder(filled ? Brand.cobalt : Brand.line))
    }

    private func modeButton(_ mode: ChannelChoice) -> some View {
        let selected = controller.settings.channelMode == mode
        return Button { controller.setChannelMode(mode) } label: {
            Text(mode.rawValue)
                .font(Brand.text(13, semibold: true))
                .padding(.horizontal, 14)
                .frame(height: 28)
                .foregroundStyle(selected ? Brand.ink : Brand.muted)
                .background(Capsule().fill(selected ? Color.white : Color.clear))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Banner

    private var currentBanner: Banner? {
        if case .error(let error) = controller.state {
            return error == .permissionBlocked ? .permission : .error(error.message)
        }
        if let failure = controller.syncFailure {
            return .syncFailed(failure)
        }
        if let side = controller.sides.first(where: { controller.timingNotice.contains($0) }) {
            return .checkTiming(side)
        }
        if !controller.hasAnySpeakerChosen {
            return .pairSpeakers
        }
        return nil
    }
}

struct StatusText {
    let label: String
    let detail: String
    let lamp: Color

    @MainActor init(controller: KyberController) {
        switch controller.state {
        case .stopped(.sleep): (label, detail, lamp) = ("paused", "mac slept", Brand.dim)
        case .stopped(.allLost): (label, detail, lamp) = ("stopped", "all speakers lost", Brand.dim)
        case .stopped: (label, detail, lamp) = ("stopped", "", Brand.dim)
        case .playing: (label, detail, lamp) = ("playing", controller.settings.channelMode.rawValue, Brand.live)
        case .degraded(let lost): (label, detail, lamp) = ("playing", "\(lost.map(\.letter).joined(separator: ", ")) lost", Brand.check)
        case .syncing: (label, detail, lamp) = ("syncing", controller.sync?.method.rawValue ?? "", Brand.check)
        case .test(let left): (label, detail, lamp) = ("test", "\(left) s", Brand.live)
        case .error(.permissionBlocked): (label, detail, lamp) = ("no audio", "", Brand.lost)
        case .error: (label, detail, lamp) = ("error", "", Brand.lost)
        }
    }
}

@MainActor
struct TransportButton: View {
    let controller: KyberController

    var body: some View {
        let running = controller.isRouting
        let enabled = running || controller.canStart
        Button(action: controller.toggleRun) {
            ZStack {
                Circle().fill(running ? Brand.ink : (enabled ? Brand.orange : Brand.line))
                if running {
                    RoundedRectangle(cornerRadius: 2.5).fill(Brand.orange).frame(width: 12, height: 12)
                } else {
                    Image(systemName: "play.fill")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(enabled ? Brand.ink : Brand.scale)
                        .offset(x: 1.5)
                }
            }
            .frame(width: 48, height: 48)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(controller.notReadyReason ?? (running ? "stop" : "play"))
        .accessibilityLabel(running ? "stop" : "play")
        .accessibilityHint(enabled ? "" : (controller.notReadyReason ?? ""))
    }
}

enum Banner: Equatable {
    case pairSpeakers
    case checkTiming(Side)
    case syncFailed(String)
    case permission
    case error(String)
}

@MainActor
struct BannerView: View {
    let banner: Banner
    let controller: KyberController

    var body: some View {
        switch banner {
        case .pairSpeakers:
            row(background: Brand.sand) {
                Text("pair two speakers").font(Brand.text(13, semibold: true))
                Spacer()
                pill("bluetooth") { SystemLinks.open(SystemLinks.bluetooth) }
            }
        case .checkTiming(let side):
            row(background: Brand.checkBackground) {
                Circle().fill(Brand.check).frame(width: 7, height: 7)
                Text("check timing").font(Brand.text(13, semibold: true))
                Text("\(side.letter) is back").font(Brand.text(13)).foregroundStyle(Brand.muted)
                Spacer()
                pill("test") { controller.startTest() }
                dismiss { controller.dismissTimingNotice(side) }
            }
        case .syncFailed(let message):
            row(background: Brand.checkBackground) {
                Circle().fill(Brand.check).frame(width: 7, height: 7)
                Text("sync didn't apply").font(Brand.text(13, semibold: true))
                Text(message).font(Brand.text(13)).foregroundStyle(Brand.muted).lineLimit(1)
                Spacer()
                dismiss { controller.dismissSyncFailure() }
            }
        case .permission:
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("allow system audio").font(Brand.text(13, semibold: true))
                    Text("Privacy & Security › Screen & System Audio Recording")
                        .font(Brand.text(12)).foregroundStyle(Brand.muted)
                }
                HStack {
                    pill("open settings") { SystemLinks.open(SystemLinks.audioCapture) }
                    Spacer()
                    dismiss { controller.dismissError() }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Brand.errorBackground))
        case .error(let message):
            row(background: Brand.errorBackground) {
                Circle().fill(Brand.lost).frame(width: 7, height: 7)
                Text(message).font(Brand.text(13, semibold: true)).lineLimit(2)
                Spacer()
                dismiss { controller.dismissError() }
            }
        }
    }

    private func row<Content: View>(background: Color, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) { content() }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(background))
    }

    private func pill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Brand.text(13, semibold: true))
                .foregroundStyle(Brand.cream)
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(Capsule().fill(Brand.ink))
        }
        .buttonStyle(.plain)
    }

    private func dismiss(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Brand.muted)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("dismiss")
    }
}
