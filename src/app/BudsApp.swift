import SwiftUI
import ServiceManagement

// MARK: - Login item

/// Registers the app as a login item through SMAppService, so it survives reboots
/// without the user hand-adding it in System Settings.
enum LoginItem {
    static var isEnabled: Bool {
        if #available(macOS 13.0, *) { return SMAppService.mainApp.status == .enabled }
        return false
    }

    static func set(_ enabled: Bool) -> Bool {
        guard #available(macOS 13.0, *) else { return false }
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            } else {
                if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            }
            return true
        } catch {
            return false
        }
    }
}

// MARK: - Bundled artwork

enum Artwork {
    /// realme wordmark glyph, alpha-thresholded for the menu bar. Template so macOS
    /// tints it for light/dark and for the highlighted state.
    static let menuBar: NSImage? = {
        guard let path = Bundle.main.path(forResource: "menubar", ofType: "png"),
              let image = NSImage(contentsOfFile: path) else { return nil }
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }()

    /// Optional product render shown in the panel header. Drop `product.png` into
    /// assets/ and rebuild; the header falls back to an SF Symbol when absent.
    static let product: NSImage? = {
        guard let path = Bundle.main.path(forResource: "product", ofType: "png") else { return nil }
        return NSImage(contentsOfFile: path)
    }()
}

// MARK: - Glass helpers

/// Liquid Glass where available, material fallback otherwise.
private struct GlassPanel: ViewModifier {
    var radius: CGFloat
    var interactive: Bool = false

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if interactive {
                content.glassEffect(.regular.interactive(), in: .rect(cornerRadius: radius))
            } else {
                content.glassEffect(.regular, in: .rect(cornerRadius: radius))
            }
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius))
        }
    }
}

/// Circular variant, for Control Center-style icon buttons.
private struct GlassCircle: ViewModifier {
    var interactive: Bool = false

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if interactive {
                content.glassEffect(.regular.interactive(), in: .circle)
            } else {
                content.glassEffect(.regular, in: .circle)
            }
        } else {
            content.background(.ultraThinMaterial, in: Circle())
        }
    }
}

private extension View {
    func glassPanel(radius: CGFloat, interactive: Bool = false) -> some View {
        modifier(GlassPanel(radius: radius, interactive: interactive))
    }

    func glassCircle(interactive: Bool = false) -> some View {
        modifier(GlassCircle(interactive: interactive))
    }
}

// MARK: - Motion

/// Press feedback. Deliberately restrained — the system's own controls compress a
/// couple of percent and settle without overshoot.
private struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.snappy(duration: 0.28), value: configuration.isPressed)
    }
}

/// SF Symbol bounce when a value changes, where the OS supports it.
private struct BounceOnChange<V: Equatable>: ViewModifier {
    let value: V

    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.symbolEffect(.bounce, value: value)
        } else {
            content
        }
    }
}

private extension View {
    func bounce<V: Equatable>(on value: V) -> some View {
        modifier(BounceOnChange(value: value))
    }
}

// MARK: - Battery

private struct BatteryTile: View {
    let label: String
    let symbol: String
    let level: Int?
    var charging: Bool = false

    @State private var appeared = false

    private var tint: Color {
        if charging { return .green }
        guard let level else { return .secondary }
        if level <= 15 { return .red }
        if level <= 30 { return .orange }
        return .green
    }

    var body: some View {
        VStack(spacing: 7) {
            // Progress ring — circular gauge instead of a bar.
            ZStack {
                Circle()
                    .stroke(.quaternary, lineWidth: 3)
                Circle()
                    // Sweeps up from empty when the panel opens, then tracks changes.
                    .trim(from: 0, to: appeared ? CGFloat(level ?? 0) / 100 : 0)
                    .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.smooth(duration: 0.85), value: level)
                    .animation(.smooth(duration: 0.85), value: appeared)

                Image(systemName: charging ? "bolt.fill" : symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(charging ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                    .bounce(on: charging)
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 42, height: 42)
            .onAppear {
                withAnimation(.smooth(duration: 0.85).delay(0.08)) {
                    appeared = true
                }
            }

            Text(level.map { "\($0)%" } ?? "—")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.smooth(duration: 0.45), value: level)

            Text(label)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 13)
        .padding(.horizontal, 6)
        .glassPanel(radius: 22)
    }
}

// MARK: - Noise mode

private struct ModeButton: View {
    let mode: NoiseMode
    let isSelected: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: mode.symbol)
                    .font(.system(size: 19, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    // Dark glyph on the white fill, the way Control Center inverts
                    // its active controls.
                    .foregroundStyle(isSelected ? AnyShapeStyle(.black) : AnyShapeStyle(.primary))
                    .bounce(on: isSelected)
                    .frame(width: 56, height: 56)
                    .background {
                        Circle()
                            .fill(.white)
                            .opacity(isSelected ? 1 : 0)
                            .scaleEffect(isSelected ? 1 : 0.6)
                    }
                    .glassCircle(interactive: true)
                    .brightness(hovering && !isSelected ? 0.07 : 0)
                    // Without an explicit hit shape the glass backdrop can swallow
                    // clicks, so only presses on the glyph itself would register.
                    .contentShape(Circle())

                Text(mode.shortTitle)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.45), value: isSelected)
        .animation(.smooth(duration: 0.28), value: hovering)
    }
}

// MARK: - Dynamic bass

private struct BassControl: View {
    @ObservedObject var controller: BudsController
    /// Live drag position; committed to the buds on release so we don't flood the channel.
    @State private var draft: Double?

    var body: some View {
        if let bass = controller.bass {
            let shown = draft ?? Double(bass.current)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("DYNAMIC BASS")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .kerning(0.5)
                    Spacer()
                    Text(shown > 0 ? "+\(Int(shown))" : "\(Int(shown))")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 9) {
                    Image(systemName: "speaker.wave.1")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)

                    Slider(
                        value: Binding(get: { shown }, set: { draft = $0 }),
                        in: Double(bass.min)...Double(bass.max),
                        step: 1,
                        onEditingChanged: { editing in
                            guard !editing, let value = draft else { return }
                            controller.setBass(Int(value))
                            draft = nil
                        }
                    )
                    .controlSize(.small)
                    .tint(.white)

                    Image(systemName: "speaker.wave.3.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glassPanel(radius: 22)
            }
        }
    }
}

// MARK: - Feature toggles

private struct FeatureRow: View {
    let feature: FeatureSwitch
    let isOn: Bool
    let action: (Bool) -> Void

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: feature.symbol)
                .font(.system(size: 14, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isOn ? AnyShapeStyle(.black) : AnyShapeStyle(.secondary))
                .bounce(on: isOn)
                .frame(width: 34, height: 34)
                .background {
                    Circle()
                        .fill(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.quaternary))
                        .scaleEffect(isOn ? 1 : 0.88)
                }
                .animation(.smooth(duration: 0.42), value: isOn)

            VStack(alignment: .leading, spacing: 1) {
                Text(feature.title)
                    .font(.system(size: 12, weight: .medium))
                Text(feature.subtitle)
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            Toggle("", isOn: Binding(get: { isOn }, set: action))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(.white)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .glassPanel(radius: 25)
    }
}

// MARK: - Panel

struct BudsPanel: View {
    @ObservedObject var controller: BudsController
    /// Collapsed by default: battery and noise control cover the common case.
    /// Remembered across launches.
    @AppStorage("panelExpanded") private var expanded = false
    @State private var spin: Double = 0
    @State private var launchAtLogin = LoginItem.isEnabled

    private var statusColor: Color {
        switch controller.status {
        case .connected:    return .green
        case .connecting:   return .orange
        case .disconnected: return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {

            // Header
            HStack(spacing: 9) {
                Group {
                    if let product = Artwork.product {
                        Image(nsImage: product)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: "airpodspro")
                            .font(.system(size: 19))
                    }
                }
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 1) {
                    if controller.available.count > 1 {
                        // More than one supported device is connected, so let the user
                        // choose which one this panel controls.
                        Menu {
                            ForEach(controller.available) { device in
                                Button {
                                    controller.select(device.id)
                                } label: {
                                    if device.id == controller.activeAddress {
                                        Label(device.name, systemImage: "checkmark")
                                    } else {
                                        Text(device.name)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(controller.deviceName)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 7, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    } else {
                        Text(controller.deviceName)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    HStack(spacing: 5) {
                        switch controller.feedback {
                        case .applied:
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.green)
                            Text("Applied")
                                .font(.system(size: 10))
                                .foregroundStyle(.green)
                        case .rejected:
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.orange)
                            Text("Rejected by buds")
                                .font(.system(size: 10))
                                .foregroundStyle(.orange)
                        case nil:
                            Circle().fill(statusColor).frame(width: 6, height: 6)
                            Text(controller.status.label)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .animation(.smooth(duration: 0.38), value: controller.feedback)
                }

                Spacer()

                Button {
                    withAnimation(.smooth(duration: 0.95)) { spin += 360 }
                    controller.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(spin))
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(PressableStyle(scale: 0.85))
                .glassCircle(interactive: true)
                .disabled(controller.status != .connected)
            }

            // Battery — case sits in the middle, matching the physical layout.
            HStack(spacing: 8) {
                BatteryTile(label: "LEFT", symbol: "airpod.left",
                            level: controller.battery.left,
                            charging: controller.battery.leftCharging)
                BatteryTile(label: "CASE", symbol: "case",
                            level: controller.battery.caseLevel,
                            charging: controller.battery.caseCharging)
                BatteryTile(label: "RIGHT", symbol: "airpod.right",
                            level: controller.battery.right,
                            charging: controller.battery.rightCharging)
            }

            // Noise control
            VStack(alignment: .leading, spacing: 7) {
                Text("NOISE CONTROL")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .kerning(0.5)

                HStack(spacing: 8) {
                    ForEach(NoiseMode.allCases) { mode in
                        ModeButton(mode: mode, isSelected: controller.mode == mode) {
                            controller.setMode(mode)
                        }
                    }
                }
                .disabled(controller.status != .connected)
                .opacity(controller.status == .connected ? 1 : 0.5)
            }

            if expanded {
                BassControl(controller: controller)
                    .disabled(controller.status != .connected)
                    .transition(.move(edge: .top).combined(with: .opacity))

                VStack(spacing: 6) {
                    ForEach(Array(FeatureSwitch.allCases.enumerated()), id: \.element.id) { index, feature in
                        FeatureRow(feature: feature,
                                   isOn: controller.switches[feature.rawValue] ?? false) { on in
                            controller.setSwitch(feature, on: on)
                        }
                        // Rows cascade in rather than appearing as one block.
                        .transition(
                            .asymmetric(
                                insertion: .offset(y: -10).combined(with: .opacity)
                                    .animation(.smooth(duration: 0.45)
                                        .delay(Double(index) * 0.045)),
                                removal: .opacity.animation(.easeOut(duration: 0.2))
                            )
                        )
                    }
                }
                .disabled(controller.status != .connected)
            }

            Button {
                withAnimation(.smooth(duration: 0.52)) { expanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    // Cross-dissolve with a vertical slide, so the word travels the
                    // same direction the panel is about to move.
                    ZStack {
                        Text("More")
                            .opacity(expanded ? 0 : 1)
                            .offset(y: expanded ? -7 : 0)
                        Text("Less")
                            .opacity(expanded ? 1 : 0)
                            .offset(y: expanded ? 0 : 7)
                    }
                    .frame(width: 32)

                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .contentShape(RoundedRectangle(cornerRadius: 20))
                .animation(.smooth(duration: 0.48), value: expanded)
            }
            .buttonStyle(PressableStyle(scale: 0.96))
            .glassPanel(radius: 20, interactive: true)

            Divider().opacity(0.5)

            // Footer
            HStack(spacing: 6) {
                if let firmware = controller.firmware {
                    Text("Firmware \(firmware)")
                } else {
                    Text("realme Buds control")
                }
                if let hasProfile = controller.personalNCProfile {
                    Text("·")
                    Image(systemName: "ear.badge.waveform")
                        .font(.system(size: 9))
                    Text(hasProfile ? "Personalised NC ready" : "No NC profile")
                }
                Spacer()

                Toggle("Open at Login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { wanted in
                        if LoginItem.set(wanted) { launchAtLogin = wanted }
                    }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.mini)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)

                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
        }
        .padding(15)
        .frame(width: 310)
    }
}

// MARK: - App

@main
struct BudsMenuBarApp: App {
    @StateObject private var controller = BudsController()

    private var menuBarTitle: String {
        guard let left = controller.battery.left, let right = controller.battery.right else { return "" }
        return " \(min(left, right))%"
    }

    var body: some Scene {
        MenuBarExtra {
            BudsPanel(controller: controller)
                .onAppear {
                    // An accessory app's panel isn't key until the app activates, which
                    // otherwise costs the user a throwaway click to focus it first.
                    NSApp.activate(ignoringOtherApps: true)
                    // start() is a no-op when already connected; refresh pulls fresh
                    // battery and switch state every time the panel is opened.
                    controller.start()
                    controller.refresh()
                }
        } label: {
            HStack(spacing: 2) {
                if let icon = Artwork.menuBar {
                    Image(nsImage: icon)
                } else {
                    Image(systemName: "airpodspro")
                }
                if !menuBarTitle.isEmpty { Text(menuBarTitle) }
            }
            // The panel's view is only built when the icon is clicked, so connecting
            // there would leave the app idle until first open — no menu bar battery
            // and no low-battery notifications. The label exists from launch.
            .onAppear { controller.start() }
        }
        .menuBarExtraStyle(.window)
    }
}
