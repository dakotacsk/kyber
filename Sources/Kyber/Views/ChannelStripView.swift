import KyberCore
import SwiftUI

/// One speaker: picker, volume fader, mute, delay. A is cobalt, B is orange.
@MainActor
struct ChannelStripView: View {
    let side: Side
    let controller: KyberController

    @State private var delayText = ""
    @FocusState private var delayFocused: Bool

    private var device: OutputDevice? { controller.device(for: side) }
    private var memory: DeviceMemory? { controller.memory(for: side) }
    private var chosen: Bool { controller.settings.uid(for: side) != nil }
    private var alive: Bool { controller.isAlive(side) }
    private var usable: Bool { chosen && alive }
    private var volume: Double { memory?.volume ?? DeviceMemory.defaultVolume }
    private var delay: Int { memory?.delayMs ?? 0 }
    private var muted: Bool { memory?.muted ?? false }
    private var accent: Color { Brand.accent(side) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                headerRow
                DevicePicker(side: side, controller: controller)
                statusRow
                    .frame(height: 20, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 12) {
                faderRow
                muteButton
                delaySection
            }
            .opacity(usable ? 1 : 0.4)
            .disabled(!usable)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Brand.line))
        .onAppear { delayText = "\(delay)" }
        .onChange(of: delay) { _, new in if !delayFocused { delayText = "\(new)" } }
        .onChange(of: delayFocused) { _, focused in if !focused { commitDelayText() } }
    }

    // MARK: Header

    private var headerRow: some View {
        HStack {
            Text(side.letter)
                .font(Brand.display(13))
                .foregroundStyle(Brand.onAccent(side))
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(accent))
                .accessibilityLabel("speaker \(side.letter)")
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(lamp.color).frame(width: 7, height: 7)
                Text(lamp.label).font(Brand.text(12, semibold: true)).foregroundStyle(lamp.text)
            }
            .accessibilityElement(children: .combine)
            if controller.settings.canRemoveSlot {
                Button { controller.removeSpeaker(side) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Brand.muted)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Brand.sand))
                }
                .buttonStyle(.plain)
                .disabled(controller.isSyncing)
                .help("remove \(side.letter)")
                .accessibilityLabel("remove speaker \(side.letter)")
            }
        }
        .frame(height: 20)
    }

    private enum Tone { case live, ready, check, lost, none }

    private var lamp: (tone: Tone, label: String, color: Color, text: Color) {
        guard chosen else { return (.none, "no speaker", Color(hex: 0xE4D8CC), Brand.muted) }
        guard alive else { return (.lost, controller.isRouting ? "lost" : "off", Brand.lost, Brand.lostText) }
        if controller.isRouting {
            if controller.timingNotice.contains(side) { return (.check, "check", Brand.check, Brand.checkText) }
            return (.live, "live", Brand.live, Brand.liveText)
        }
        return (.ready, "ready", Brand.dim, Brand.muted)
    }

    @ViewBuilder
    private var statusRow: some View {
        if usable, let level = controller.lowHardwareVolume[side] {
            HStack(spacing: 6) {
                Text(level == 0 ? "speaker muted" : "speaker at \(Int((level * 100).rounded()))%")
                    .font(Brand.text(12, semibold: true))
                    .foregroundStyle(Brand.checkText)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button { controller.raiseHardwareVolume(side) } label: {
                    Text(level == 0 ? "unmute" : "raise")
                        .font(Brand.text(11, semibold: true))
                        .foregroundStyle(Brand.ink)
                        .padding(.horizontal, 10)
                        .frame(height: 20)
                        .background(Capsule().fill(Brand.check.opacity(0.22)))
                }
                .buttonStyle(.plain)
                .help("turn this speaker up in macOS to \(Int(KyberController.raisedHardwareVolume * 100))%")
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(level == 0 ? "speaker muted in macOS" : "speaker set low in macOS")
        } else {
            Text(statusLine)
                .font(Brand.text(12))
                .foregroundStyle(lamp.tone == .lost ? Brand.lostText : Brand.muted)
                .lineLimit(1)
        }
    }

    private var statusLine: String {
        guard chosen else { return "" }
        guard let device, device.isAlive else { return "disconnected" }
        if controller.timingNotice.contains(side) { return "fading in" }
        return device.sampleRateLabel
    }

    // MARK: Fader

    private var faderRow: some View {
        HStack(alignment: .bottom, spacing: 12) {
            FaderScale().frame(width: 22, height: 150)
            VerticalFader(value: volume, accent: accent, soft: Brand.accentSoft(side), greyed: muted) { new in
                controller.setVolume(new, side: side)
            }
            .frame(width: 28, height: 150)
            .accessibilityElement()
            .accessibilityLabel("speaker \(side.letter) volume")
            .accessibilityValue("\(Int((volume * 100).rounded())) percent")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: controller.setVolume(volume + 0.05, side: side)
                case .decrement: controller.setVolume(volume - 0.05, side: side)
                @unknown default: break
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("\(Int((volume * 100).rounded()))")
                        .font(Brand.display(38))
                        .tracking(-1)
                        .monospacedDigit()
                        .foregroundStyle(muted ? Brand.dim : Brand.ink)
                    Text("%").font(Brand.text(14, semibold: true)).foregroundStyle(Brand.muted)
                }
                Text(muted ? "muted" : dbLabel)
                    .font(Brand.text(12))
                    .monospacedDigit()
                    .foregroundStyle(Brand.muted)
            }
            .accessibilityHidden(true)
            Spacer(minLength: 0)
        }
        .frame(height: 150)
    }

    private var dbLabel: String {
        let gain = volume * volume
        guard gain > 0 else { return "−∞ dB" }
        let db = Int((20 * log10(gain)).rounded())
        return db == 0 ? "0 dB" : "−\(abs(db)) dB"
    }

    private var muteButton: some View {
        Button { controller.toggleMute(side) } label: {
            Text(muted ? "muted" : "mute")
                .font(Brand.text(13, semibold: true))
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .foregroundStyle(muted ? Brand.cream : Brand.ink)
                .background(Capsule().fill(muted ? Brand.ink : Color.white))
                .overlay(Capsule().strokeBorder(muted ? Brand.ink : Brand.line))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("mute speaker \(side.letter)")
        .accessibilityAddTraits(muted ? .isSelected : [])
    }

    // MARK: Delay

    private var delaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("delay").font(Brand.text(12, semibold: true)).foregroundStyle(Brand.muted)
                Spacer()
                if let sync = controller.lastSync {
                    let lag = sync.latencies[side].map { "\(Int($0.rounded())) ms" } ?? "?"
                    Text("\(sync.fromSavedLags ? "saved" : "synced") · \(sync.method.rawValue)")
                        .font(Brand.text(11, semibold: true))
                        .foregroundStyle(Brand.liveText)
                        .help(sync.fromSavedLags
                              ? "from this device's saved \(sync.method.rawValue) lag (\(lag)); editing the delay switches back to manual"
                              : "set by \(sync.method.rawValue) sync, lag \(lag); editing the delay switches back to manual")
                }
            }
            HStack(spacing: 6) {
                stepButton("−", by: -1)
                HStack(spacing: 4) {
                    TextField("0", text: $delayText)
                        .textFieldStyle(.plain)
                        .font(Brand.display(15, heavy: false))
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 42)
                        .focused($delayFocused)
                        .onSubmit(commitDelayText)
                        .accessibilityLabel("speaker \(side.letter) delay in milliseconds")
                    Text("ms").font(Brand.text(12)).foregroundStyle(Brand.muted)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Brand.sand))
                stepButton("+", by: 1)
            }
            DelaySlider(value: delay, color: muted ? Brand.dim : accent) { setDelayFromControl($0) }
                .frame(height: 12)
                .accessibilityElement()
                .accessibilityLabel("speaker \(side.letter) delay")
                .accessibilityValue("\(delay) milliseconds")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: controller.nudgeDelay(10, side: side)
                    case .decrement: controller.nudgeDelay(-10, side: side)
                    @unknown default: break
                    }
                }
        }
    }

    private func stepButton(_ title: String, by: Int) -> some View {
        Button { setDelayFromControl(delay + by) } label: {
            Text(title)
                .font(Brand.text(16, semibold: true))
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Brand.sand))
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(by < 0 ? "decrease delay" : "increase delay")
    }

    /// Slider and − / + win over a half-typed value: the box shows the new delay and loses focus.
    /// The text is set first so the focus-loss commit doesn't re-apply the old typed number.
    private func setDelayFromControl(_ ms: Int) {
        let clamped = min(max(ms, 0), DeviceMemory.maxDelayMs)
        delayText = "\(clamped)"
        delayFocused = false
        controller.setDelay(clamped, side: side)
    }

    /// FR-13: typed digits commit on Return or focus loss; anything invalid snaps back.
    private func commitDelayText() {
        let digits = delayText.filter(\.isNumber)
        if let value = Int(digits) {
            controller.setDelay(value, side: side)
        }
        delayText = "\(controller.memory(for: side)?.delayMs ?? 0)"
    }
}

/// The picker button and its menu of outputs (FR-1 to FR-4).
@MainActor
struct DevicePicker: View {
    let side: Side
    let controller: KyberController

    var body: some View {
        let current = controller.settings.uid(for: side)
        Menu {
            ForEach(controller.outputs) { output in
                let shown = controller.settings.devices[output.uid]?.nickname ?? output.name
                if let other = controller.settings.side(of: output.uid), other != side {
                    Button("\(shown) · \(other.letter)") {}.disabled(true)
                } else {
                    Button {
                        try? controller.assign(output.uid, to: side)
                    } label: {
                        if output.uid == current { Label(shown, systemImage: "checkmark") } else { Text(shown) }
                    }
                    .disabled(!output.isAlive)
                }
            }
            if let current, !controller.outputs.contains(where: { $0.uid == current }) {
                Button("\(controller.memory(for: side)?.displayName ?? current) · off") {}.disabled(true)
            }
            Divider()
            if current != nil {
                Button("none") { try? controller.assign(nil, to: side) }
            }
            Button("bluetooth settings…") { SystemLinks.open(SystemLinks.bluetooth) }
            Button("devices…") { WindowOpener.open("devices") }
            if let lags = controller.memory(for: side)?.lags, !lags.isEmpty {
                Divider()
                let summary = lags.keys.sorted().map { "\($0) \(Int((lags[$0] ?? 0).rounded())) ms" }.joined(separator: ", ")
                Button("forget saved lag (\(summary))") { controller.forgetSavedLag(side) }
            }
            if controller.settings.canRemoveSlot {
                Divider()
                Button("remove \(side.letter)") { controller.removeSpeaker(side) }
            }
        } label: {
            HStack {
                Text(title)
                    .font(Brand.text(13, semibold: true))
                    .foregroundStyle(current == nil ? Brand.muted : Brand.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Brand.muted)
            }
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Brand.sand))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("choose speaker \(side.letter)")
        .accessibilityValue(title)
    }

    private var title: String {
        if controller.settings.uid(for: side) != nil { return controller.name(for: side) }
        return "choose speaker"
    }
}

/// Halftone vertical fader. Drag anywhere on it to set the level.
@MainActor
struct VerticalFader: View {
    let value: Double
    let accent: Color
    let soft: Color
    let greyed: Bool
    let onChange: (Double) -> Void

    private let capHeight: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            let travel = geo.size.height - capHeight
            let capY = travel * (1 - value)
            ZStack(alignment: .top) {
                Capsule().fill(Brand.track).frame(width: 10).padding(.vertical, 6)
                VStack {
                    Spacer(minLength: 0)
                    HalftoneFill(dot: greyed ? Color(hex: 0xB9AEA4) : accent, tint: greyed ? Color(hex: 0xEDE3D8) : soft)
                        .frame(width: 10, height: max(0, travel * value))
                        .clipShape(Capsule())
                        .padding(.bottom, 6)
                }
                Capsule()
                    .fill(greyed ? Brand.dim : accent)
                    .frame(width: 28, height: capHeight)
                    .shadow(color: Brand.ink.opacity(0.25), radius: 1, y: 1)
                    .offset(y: capY)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let v = 1 - (g.location.y - capHeight / 2) / travel
                onChange(min(max(Double(v), 0), 1))
            })
        }
    }
}

@MainActor
struct HalftoneFill: View {
    let dot: Color
    let tint: Color
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(tint))
            var y: CGFloat = 2
            while y < size.height {
                var x: CGFloat = 1
                while x < size.width {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 1.3, y: size.height - y - 1.3, width: 2.6, height: 2.6)), with: .color(dot))
                    x += 4
                }
                y += 4
            }
        }
    }
}

@MainActor
struct FaderScale: View {
    var body: some View {
        ZStack(alignment: .topTrailing) {
            ForEach([100, 75, 50, 25, 0], id: \.self) { mark in
                Text("\(mark)")
                    .font(Brand.text(10))
                    .foregroundStyle(Brand.scale)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .offset(y: CGFloat(100 - mark) / 100 * 138)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityHidden(true)
    }
}

/// Thin 0–1000 ms slider in the side's color (matches the design; native sliders render too faint on white).
struct DelaySlider: View {
    let value: Int
    let color: Color
    let onChange: (Int) -> Void

    var body: some View {
        GeometryReader { geo in
            let fraction = CGFloat(value) / CGFloat(DeviceMemory.maxDelayMs)
            let travel = geo.size.width - 16
            ZStack(alignment: .leading) {
                Capsule().fill(Brand.track).frame(height: 4)
                Capsule().fill(color).frame(width: max(4, travel * fraction + 8), height: 4)
                Capsule().fill(color).frame(width: 16, height: 12).offset(x: travel * fraction)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let f = min(max((g.location.x - 8) / travel, 0), 1)
                onChange(Int((f * CGFloat(DeviceMemory.maxDelayMs)).rounded()))
            })
        }
    }
}
