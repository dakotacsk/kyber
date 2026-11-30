import KyberCore
import SwiftUI

/// The "devices" window: saved setups (FR-37) and every device kyber. remembers (FR-38).
@MainActor
struct DevicesView: View {
    let controller: KyberController

    @State private var naming: Naming?
    @State private var nameText = ""
    @State private var problem: String?
    @State private var confirming: Confirm?

    enum Naming: Equatable {
        case newSetup
        case setup(UUID)
        case device(String)
    }

    enum Confirm: Equatable {
        case deleteSetup(UUID)
        case forgetDevice(String)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                setupsSection
                devicesSection
            }
            .padding(20)
        }
        .frame(width: 480)
        .frame(minHeight: 360, maxHeight: .infinity)
        .background(Brand.cream)
        .foregroundStyle(Brand.ink)
        .alert(namingTitle, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("name", text: $nameText)
            Button("save") { commitName() }
            Button("cancel", role: .cancel) { naming = nil }
        } message: {
            if case .device = naming { Text("leave empty to use the system name") }
        }
        .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("ok", role: .cancel) { problem = nil }
        }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            Button(confirmButton, role: .destructive) { performConfirm() }
            Button("cancel", role: .cancel) { confirming = nil }
        } message: {
            Text(confirmMessage)
        }
    }

    // MARK: Setups

    private var setupsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionTitle("setups")
                Spacer()
                pill("save current", filled: true) { startNaming(.newSetup, text: "") }
                    .disabled(!controller.settings.slots.allSatisfy { $0 != nil })
                    .opacity(controller.settings.slots.allSatisfy { $0 != nil } ? 1 : 0.4)
                    .help(controller.settings.slots.allSatisfy { $0 != nil }
                          ? "save these speakers, levels and delays" : SetupError.incomplete.message)
            }
            if controller.settings.setups.isEmpty {
                emptyCard("no setups yet", detail: "choose speakers and delays, then save current")
            }
            ForEach(controller.settings.setups) { setup in
                setupCard(setup)
            }
        }
    }

    private func setupCard(_ setup: Setup) -> some View {
        let isCurrent = controller.currentSetup?.id == setup.id
        let edited = isCurrent && controller.differs(from: setup)
        let index = controller.settings.setups.firstIndex { $0.id == setup.id } ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(setup.name).font(Brand.text(15, semibold: true)).lineLimit(1)
                if isCurrent {
                    tag(edited ? "edited" : "current", color: edited ? Brand.checkText : Brand.liveText)
                }
                Spacer(minLength: 8)
                pill(isCurrent && !edited ? "in use" : "use", filled: false) { controller.applySetup(setup.id) }
                    .disabled((isCurrent && !edited) || controller.isSyncing)
                    .opacity((isCurrent && !edited) || controller.isSyncing ? 0.4 : 1)
                    .accessibilityLabel("use \(setup.name)")
                Menu {
                    Button("update from current") {
                        do { try controller.updateSetup(setup.id) } catch { problem = (error as? SetupError)?.message }
                    }
                    .disabled(!controller.settings.slots.allSatisfy { $0 != nil })
                    Button("rename…") { startNaming(.setup(setup.id), text: setup.name) }
                    Divider()
                    Button("move up") { controller.moveSetup(setup.id, by: -1) }.disabled(index == 0)
                    Button("move down") { controller.moveSetup(setup.id, by: 1) }
                        .disabled(index == controller.settings.setups.count - 1)
                    Divider()
                    Button("delete…") { confirming = .deleteSetup(setup.id) }
                } label: {
                    moreLabel
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("more for \(setup.name)")
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(setup.slots.enumerated()), id: \.offset) { i, uid in
                    let side = Side.allCases[i]
                    let saved = setup.devices[uid]
                    let connected = controller.outputs.first { $0.uid == uid }?.isAlive == true
                    HStack(spacing: 8) {
                        badge(side, size: 18)
                        Text(controller.deviceName(uid, in: setup))
                            .font(Brand.text(13, semibold: true))
                            .foregroundStyle(connected ? Brand.ink : Brand.muted)
                            .lineLimit(1)
                        if !connected { Text("off").font(Brand.text(12)).foregroundStyle(Brand.muted) }
                        Spacer(minLength: 8)
                        Text(values(volume: saved?.volume, muted: saved?.muted ?? false, delay: saved?.delayMs ?? 0))
                            .font(Brand.text(12))
                            .monospacedDigit()
                            .foregroundStyle(Brand.muted)
                    }
                }
            }
            Text(setup.channelMode.rawValue).font(Brand.text(12)).foregroundStyle(Brand.muted)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(isCurrent ? Brand.accent(.a).opacity(0.35) : Brand.line))
    }

    // MARK: Devices

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("devices")
            let profiles = controller.deviceProfiles
            if profiles.isEmpty {
                emptyCard("no devices yet", detail: "devices you choose for a slot show up here")
            }
            ForEach(profiles) { profile in
                deviceCard(profile)
            }
        }
    }

    private func deviceCard(_ p: DeviceProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let side = p.side { badge(side, size: 20) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.name).font(Brand.text(15, semibold: true)).lineLimit(1)
                    if p.memory.nickname != nil {
                        Text(p.systemName).font(Brand.text(12)).foregroundStyle(Brand.muted).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Circle().fill(p.isConnected ? (p.side != nil && controller.isRouting ? Brand.live : Brand.dim) : Brand.lost)
                        .frame(width: 7, height: 7)
                    Text(status(p)).font(Brand.text(12, semibold: true))
                        .foregroundStyle(p.isConnected ? Brand.muted : Brand.lostText)
                }
                Menu {
                    Button("rename…") { startNaming(.device(p.uid), text: p.memory.nickname ?? "") }
                    if p.memory.nickname != nil {
                        Button("use system name") { controller.renameDevice(p.uid, to: "") }
                    }
                    if !p.memory.lags.isEmpty {
                        Button("forget saved lag") { controller.forgetLags(p.uid) }
                    }
                    Divider()
                    Button(p.side.map { "forget device (in use as \($0.letter))" } ?? "forget device…") {
                        confirming = .forgetDevice(p.uid)
                    }
                    .disabled(p.side != nil)
                } label: {
                    moreLabel
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("more for \(p.name)")
            }
            HStack(spacing: 6) {
                Text(values(volume: p.memory.volume, muted: p.memory.muted, delay: p.memory.delayMs))
                if let lags = lagText(p.memory) { Text("·"); Text(lags) }
            }
            .font(Brand.text(12))
            .monospacedDigit()
            .foregroundStyle(Brand.muted)
            if !p.setups.isEmpty {
                Text("in \(p.setups.joined(separator: ", "))")
                    .font(Brand.text(12))
                    .foregroundStyle(Brand.muted)
                    .lineLimit(2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Brand.line))
    }

    private func status(_ p: DeviceProfile) -> String {
        guard p.isConnected else { return "off" }
        if let side = p.side { return controller.isRouting ? "live as \(side.letter)" : "in \(side.letter)" }
        return "connected"
    }

    private func values(volume: Double?, muted: Bool, delay: Int) -> String {
        let v = "\(Int(((volume ?? DeviceMemory.defaultVolume) * 100).rounded()))%"
        return "\(muted ? "muted" : v) · \(delay) ms"
    }

    private func lagText(_ m: DeviceMemory) -> String? {
        let parts = [SyncMethod.tap, .mic].compactMap { method in
            m.lag(method).map { "\(method.rawValue) lag \(Int($0.rounded())) ms" }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Pieces

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(Brand.display(20)).tracking(-0.3).accessibilityAddTraits(.isHeader)
    }

    private func emptyCard(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Brand.text(13, semibold: true))
            Text(detail).font(Brand.text(12)).foregroundStyle(Brand.muted)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Brand.sand))
    }

    private func tag(_ text: String, color: Color) -> some View {
        Text(text).font(Brand.text(11, semibold: true)).foregroundStyle(color)
    }

    private func badge(_ side: Side, size: CGFloat) -> some View {
        Text(side.letter)
            .font(Brand.display(size * 0.6))
            .foregroundStyle(Brand.onAccent(side))
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.32, style: .continuous).fill(Brand.accent(side)))
            .accessibilityLabel("slot \(side.letter)")
    }

    private var moreLabel: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(Brand.muted)
            .frame(width: 30, height: 30)
            .background(Circle().fill(Brand.sand))
            .contentShape(Circle())
    }

    private func pill(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Brand.text(13, semibold: true))
                .padding(.horizontal, 14)
                .frame(height: 30)
                .foregroundStyle(filled ? Brand.cream : Brand.ink)
                .background(Capsule().fill(filled ? Brand.ink : Color.white))
                .overlay(Capsule().strokeBorder(filled ? Brand.ink : Brand.line))
        }
        .buttonStyle(.plain)
    }

    // MARK: Naming and confirming

    private func startNaming(_ target: Naming, text: String) {
        nameText = text
        naming = target
    }

    private var namingTitle: String {
        switch naming {
        case .newSetup: return "save setup"
        case .setup: return "rename setup"
        case .device: return "rename device"
        case nil: return ""
        }
    }

    private func commitName() {
        let target = naming
        naming = nil
        do {
            switch target {
            case .newSetup: try controller.saveSetup(named: nameText)
            case .setup(let id): try controller.renameSetup(id, to: nameText)
            case .device(let uid): controller.renameDevice(uid, to: nameText)
            case nil: break
            }
        } catch {
            problem = (error as? SetupError)?.message ?? error.localizedDescription
        }
    }

    private var confirmTitle: String {
        switch confirming {
        case .deleteSetup(let id): return "delete \(controller.settings.setups.first { $0.id == id }?.name ?? "setup")?"
        case .forgetDevice(let uid): return "forget \(controller.settings.devices[uid]?.displayName ?? "device")?"
        case nil: return ""
        }
    }

    private var confirmButton: String {
        if case .forgetDevice = confirming { return "forget" }
        return "delete"
    }

    private var confirmMessage: String {
        switch confirming {
        case .deleteSetup: return "the devices keep their own settings"
        case .forgetDevice: return "its volume, delay, saved lag and name go. setups that use it keep their copy"
        case nil: return ""
        }
    }

    private func performConfirm() {
        switch confirming {
        case .deleteSetup(let id): controller.deleteSetup(id)
        case .forgetDevice(let uid):
            do { try controller.forgetDevice(uid) } catch { problem = (error as? SetupError)?.message }
        case nil: break
        }
        confirming = nil
    }
}

/// The header's setups menu: switch setups, save the current one, or open the devices window.
@MainActor
struct SetupsMenu: View {
    let controller: KyberController
    @State private var saving = false
    @State private var nameText = ""
    @State private var problem: String?

    var body: some View {
        let current = controller.currentSetup
        let edited = current.map { controller.differs(from: $0) } ?? false
        Menu {
            ForEach(controller.settings.setups) { setup in
                Button {
                    controller.applySetup(setup.id)
                } label: {
                    if setup.id == current?.id { Label(setup.name, systemImage: "checkmark") } else { Text(setup.name) }
                }
                .disabled(controller.isSyncing)
            }
            if !controller.settings.setups.isEmpty { Divider() }
            Button("save current…") {
                nameText = current?.name ?? ""
                saving = true
            }
            .disabled(!controller.settings.slots.allSatisfy { $0 != nil })
            Button("devices…") { WindowOpener.open("devices") }
        } label: {
            HStack(spacing: 5) {
                Text(current.map { edited ? "\($0.name) · edited" : $0.name } ?? "setups")
                    .font(Brand.text(13, semibold: true))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Brand.muted)
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .frame(maxWidth: 170)
            .background(Capsule().fill(Brand.sand))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("setups")
        .accessibilityValue(current?.name ?? "none")
        .alert("save setup", isPresented: $saving) {
            TextField("name", text: $nameText)
            Button("save") {
                do { try controller.saveSetup(named: nameText) } catch { problem = (error as? SetupError)?.message }
            }
            Button("cancel", role: .cancel) {}
        } message: {
            Text("the same name replaces that setup")
        }
        .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("ok", role: .cancel) { problem = nil }
        }
    }
}
