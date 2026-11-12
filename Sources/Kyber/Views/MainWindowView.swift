import AppKit
import KyberCore
import SwiftUI

@MainActor
struct MainWindowView: View {
    let controller: KyberController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            header
            if let banner = currentBanner {
                BannerView(banner: banner, controller: controller)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            }
            HStack(alignment: .top, spacing: 12) {
                ChannelStripView(side: .a, controller: controller)
                ChannelStripView(side: .b, controller: controller)
            }
            .padding(.horizontal, 16)
            footer
        }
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
            .disabled(!testing && !controller.canStart)
            .opacity(!testing && !controller.canStart ? 0.4 : 1)
            .accessibilityLabel(testing ? "stop test sound" : "play test sound")

            Spacer(minLength: 0)
            Text("manual sync")
                .font(Brand.text(12))
                .foregroundStyle(Brand.muted)
                .help("Delays are set by ear. kyber. does not measure speaker timing.")
        }
        .frame(height: 64)
        .padding(.horizontal, 20)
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
        if let side = Side.allCases.first(where: { controller.timingNotice.contains($0) }) {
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
        case .stopped(.bothLost): (label, detail, lamp) = ("stopped", "both speakers lost", Brand.dim)
        case .stopped: (label, detail, lamp) = ("stopped", "", Brand.dim)
        case .playing: (label, detail, lamp) = ("playing", controller.settings.channelMode.rawValue, Brand.live)
        case .degraded(let lost): (label, detail, lamp) = ("playing", "\(lost.other.letter) only", Brand.check)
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
