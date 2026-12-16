import Foundation
import SwiftUI
import IOKit
import IOKit.hid

// Akko MU02 running the QMK port from adityaxavier/qmk_firmware (keyboards/akko/mu02).
// The keyboard is driven over the standard VIA raw HID interface: 32-byte reports on
// usage page 0xFF60 / usage 0x61, no report ID. Works over USB and through the 2.4G
// dongle; macOS does not expose the raw HID interface over Bluetooth.
enum MU02Protocol {
    static let vendorID = 0x342D
    static let productID = 0xE4CC
    static let usagePage = 0xFF60
    static let usage = 0x61
    static let reportSize = 32

    // VIA command ids
    static let getProtocolVersion: UInt8 = 0x01
    static let customSetValue: UInt8 = 0x07
    static let customGetValue: UInt8 = 0x08
    static let customSave: UInt8 = 0x09
    static let unhandled: UInt8 = 0xFF

    // VIA channels
    static let keyboardChannel: UInt8 = 0
    static let rgbMatrixChannel: UInt8 = 3

    // RGB matrix values (VIA brightness is 0-255, scaled by the firmware)
    static let rgbBrightness: UInt8 = 1
    static let rgbEffect: UInt8 = 2
    static let rgbSpeed: UInt8 = 3
    static let rgbColor: UInt8 = 4

    // MU02 values on the keyboard channel (see keyboards/akko/mu02/readme.md)
    static let sleepTimeout: UInt8 = 1
    static let battery: UInt8 = 2
    static let chargeState: UInt8 = 3
    static let connection: UInt8 = 4
    static let linkState: UInt8 = 5
    static let batteryValid: UInt8 = 6

    struct Effect: Identifiable { let id: UInt8; let name: String }
    // Mode numbers of the MU02 firmware build (rgb_matrix effect enum order).
    static let effects: [Effect] = [
        Effect(id: 1, name: "Solid"), Effect(id: 5, name: "Breathing"),
        Effect(id: 12, name: "Cycle"), Effect(id: 13, name: "Wave"),
        Effect(id: 15, name: "Chevron"), Effect(id: 21, name: "Beacon"),
        Effect(id: 23, name: "Raindrops"), Effect(id: 27, name: "Hue wave"),
        Effect(id: 29, name: "Pixel flow"), Effect(id: 31, name: "Heatmap"),
        Effect(id: 33, name: "Reactive"), Effect(id: 41, name: "Splash"),
        Effect(id: 45, name: "Custom"),
    ]

    struct SleepOption: Identifiable { let id: UInt8; let label: String }
    static let sleepOptions: [SleepOption] = [
        SleepOption(id: 1, label: "1 min"), SleepOption(id: 2, label: "3 min"),
        SleepOption(id: 3, label: "5 min"), SleepOption(id: 0, label: "10 min"),
        SleepOption(id: 4, label: "15 min"), SleepOption(id: 5, label: "30 min"),
        SleepOption(id: 6, label: "60 min"), SleepOption(id: 7, label: "Never"),
    ]

    // Dynamic keymap commands
    static let getKeycode: UInt8 = 0x04
    static let setKeycode: UInt8 = 0x05

    /// The ISO key between Left Shift and Z (§ ± on macOS). Matrix row 4, column 1.
    static let isoKey = (row: UInt8(4), col: UInt8(1))
    /// Base layers: 0 = Windows, 2 = Mac (selected by the switch on the keyboard).
    static let windowsLayer: UInt8 = 0
    static let macLayer: UInt8 = 2

    /// A choice for the ISO key, with the QMK keycode for the Windows and Mac base layers.
    struct KeyOption: Identifiable {
        let id: String
        let label: String
        let windows: UInt16
        let mac: UInt16
    }
    static let isoKeyOptions: [KeyOption] = [
        KeyOption(id: "default", label: "§ ± (default)", windows: 0x0064, mac: 0x0064),
        KeyOption(id: "grave", label: "` ~", windows: 0x0035, mac: 0x0035),
        KeyOption(id: "lshift", label: "Left Shift", windows: 0x00E1, mac: 0x00E1),
        KeyOption(id: "fn", label: "Fn", windows: 0x5221, mac: 0x5223), // MO(1) / MO(3)
        KeyOption(id: "esc", label: "Escape", windows: 0x0029, mac: 0x0029),
        KeyOption(id: "delete", label: "Forward Delete", windows: 0x004C, mac: 0x004C),
        KeyOption(id: "caps", label: "Caps Lock", windows: 0x0039, mac: 0x0039),
        KeyOption(id: "cmd", label: "Cmd / Win", windows: 0x00E3, mac: 0x00E3),
        KeyOption(id: "alt", label: "Option / Alt", windows: 0x00E2, mac: 0x00E2),
        KeyOption(id: "ctrl", label: "Control", windows: 0x00E0, mac: 0x00E0),
        KeyOption(id: "mute", label: "Mute", windows: 0x00A8, mac: 0x00A8),
        KeyOption(id: "play", label: "Play / Pause", windows: 0x00AE, mac: 0x00AE),
        KeyOption(id: "shot", label: "Screenshot", windows: 0x0A16, mac: 0x0A21), // Win+Shift+S / Cmd+Shift+4
        KeyOption(id: "none", label: "Nothing", windows: 0x0000, mac: 0x0000),
    ]
    static func isoKeyOption(mac keycode: UInt16) -> KeyOption? {
        isoKeyOptions.first { $0.mac == keycode }
    }

    static func connectionLabel(_ value: UInt8) -> String {
        switch value {
        case 0: return "USB"
        case 1, 2, 3: return "Bluetooth \(value)"
        case 6: return "2.4G"
        default: return "Unknown"
        }
    }

    static func packet(_ bytes: [UInt8]) -> [UInt8] {
        precondition(bytes.count <= reportSize)
        return bytes + [UInt8](repeating: 0, count: reportSize - bytes.count)
    }

    /// A reply matches a request when the command, channel and value id are echoed back.
    static func matches(_ reply: [UInt8], _ request: [UInt8]) -> Bool {
        guard reply.count >= 3, request.count >= 3 else { return false }
        if request[0] == getProtocolVersion { return reply[0] == getProtocolVersion }
        return reply[0] == request[0] && reply[1] == request[1] && reply[2] == request[2]
    }

    static func isMU02(_ device: IOHIDDevice) -> Bool {
        func int(_ key: String) -> Int? { (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue }
        return int(kIOHIDVendorIDKey) == vendorID && int(kIOHIDProductIDKey) == productID
            && int(kIOHIDPrimaryUsagePageKey) == usagePage && int(kIOHIDPrimaryUsageKey) == usage
    }
}

enum MU02Failure: Error, LocalizedError {
    case unavailable, timeout, rejected, writeFailed, changed
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Keyboard not connected"
        case .timeout: return "Keyboard did not answer. Press a key to wake it and retry."
        case .rejected: return "This firmware does not support that setting"
        case .writeFailed: return "Could not send to the keyboard"
        case .changed: return "Connection changed, please retry"
        }
    }
}

@MainActor
final class MU02Controller: ObservableObject {
    @Published private(set) var connected = false
    @Published private(set) var ready = false
    @Published private(set) var busy = false
    @Published private(set) var message = "Connect the MU02 by USB or the 2.4G dongle"
    @Published private(set) var battery: Int?
    @Published private(set) var batteryValid = false
    @Published private(set) var chargeState: UInt8 = 0 // 0 battery, 1 charging, 2 full
    @Published private(set) var connection: UInt8 = 0
    @Published private(set) var sleepIndex: UInt8 = 0
    @Published private(set) var brightness: Int = 0 // 0-255
    @Published private(set) var effect: UInt8 = 0   // 0 = lights off
    @Published private(set) var speed: Int = 0
    @Published private(set) var hue: Int = 0
    @Published private(set) var saturation: Int = 255
    @Published private(set) var isoKeyCode: UInt16 = 0x0064 // Mac layer keycode

    private var device: IOHIDDevice?
    private var generation = 0
    private var pending: (request: [UInt8], continuation: CheckedContinuation<[UInt8], Error>)?
    private var deadline: DispatchWorkItem?
    private var queue: Task<Void, Never>?
    private var lastEffect: UInt8 = 1

    var lightsOn: Bool { ready && effect != 0 }
    var batteryText: String {
        guard let battery, batteryValid else { return "—%" }
        return "\(battery)%"
    }
    var chargeLabel: String {
        switch chargeState {
        case 1: return "Charging"
        case 2: return "Fully charged"
        default: return "On battery"
        }
    }

    func bind(_ new: IOHIDDevice?) {
        if let old = device, let new, CFEqual(old, new) { return }
        generation += 1
        deadline?.cancel()
        let old = pending; pending = nil
        old?.continuation.resume(throwing: MU02Failure.changed)
        device = new
        connected = new != nil
        ready = false
        busy = false
        battery = nil
        batteryValid = false
        message = new == nil ? "Connect the MU02 by USB or the 2.4G dongle" : "Reading keyboard…"
        if new != nil { refresh() }
    }

    /// Input report from the raw HID interface.
    func receive(_ bytes: [UInt8]) {
        guard let current = pending, MU02Protocol.matches(bytes, current.request) || bytes.first == MU02Protocol.unhandled else { return }
        deadline?.cancel()
        pending = nil
        if bytes.first == MU02Protocol.unhandled {
            current.continuation.resume(throwing: MU02Failure.rejected)
        } else {
            current.continuation.resume(returning: bytes)
        }
    }

    private func check(_ token: Int) throws {
        guard !Task.isCancelled, token == generation, device != nil else { throw MU02Failure.changed }
    }

    private func transact(_ bytes: [UInt8], token: Int) async throws -> [UInt8] {
        try check(token)
        guard let device else { throw MU02Failure.unavailable }
        let request = MU02Protocol.packet(bytes)
        return try await withCheckedThrowingContinuation { continuation in
            pending = (request, continuation)
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.generation == token, let current = self.pending else { return }
                self.pending = nil
                current.continuation.resume(throwing: MU02Failure.timeout)
            }
            deadline = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: timeout)
            let result = request.withUnsafeBufferPointer {
                IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, $0.baseAddress!, $0.count)
            }
            if result != kIOReturnSuccess {
                deadline?.cancel()
                pending = nil
                continuation.resume(throwing: MU02Failure.writeFailed)
            }
        }
    }

    private func get(_ channel: UInt8, _ value: UInt8, token: Int) async throws -> [UInt8] {
        let reply = try await transact([MU02Protocol.customGetValue, channel, value], token: token)
        return Array(reply[3...])
    }

    private func set(_ channel: UInt8, _ value: UInt8, _ data: [UInt8], token: Int) async throws {
        _ = try await transact([MU02Protocol.customSetValue, channel, value] + data, token: token)
    }

    private func save(_ channel: UInt8, token: Int) async throws {
        _ = try await transact([MU02Protocol.customSave, channel], token: token)
    }

    /// Runs one keyboard operation at a time, in order.
    private func enqueue(_ label: String?, _ body: @escaping @MainActor (Int) async throws -> Void) {
        guard device != nil else { return }
        let token = generation
        let previous = queue
        queue = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, token == self.generation else { return }
            self.busy = true
            if let label { self.message = label }
            do {
                try await body(token)
            } catch {
                if token == self.generation { self.message = error.localizedDescription }
            }
            if token == self.generation { self.busy = false }
        }
    }

    func refresh() {
        enqueue(nil) { [self] token in
            _ = try await transact([MU02Protocol.getProtocolVersion], token: token)
            try await readStatus(token)
            let k = MU02Protocol.keyboardChannel, m = MU02Protocol.rgbMatrixChannel
            let sleep = try await get(k, MU02Protocol.sleepTimeout, token: token)
            let level = try await get(m, MU02Protocol.rgbBrightness, token: token)
            let mode = try await get(m, MU02Protocol.rgbEffect, token: token)
            let rate = try await get(m, MU02Protocol.rgbSpeed, token: token)
            let color = try await get(m, MU02Protocol.rgbColor, token: token)
            sleepIndex = sleep[0]
            brightness = Int(level[0])
            effect = mode[0]
            if effect != 0 { lastEffect = effect }
            speed = Int(rate[0])
            let key = MU02Protocol.isoKey
            let mapped = try await transact([MU02Protocol.getKeycode, MU02Protocol.macLayer, key.row, key.col], token: token)
            isoKeyCode = UInt16(mapped[4]) << 8 | UInt16(mapped[5])
            hue = Int(color[0]); saturation = Int(color[1])
            try check(token)
            ready = true
            message = "Changes are saved to the keyboard"
        }
    }

    /// Battery and connection only; cheap enough to poll.
    func refreshStatus() {
        guard ready else { return }
        enqueue(nil) { [self] token in try await readStatus(token) }
    }

    private func readStatus(_ token: Int) async throws {
        let k = MU02Protocol.keyboardChannel
        let valid = try await get(k, MU02Protocol.batteryValid, token: token)
        let level = try await get(k, MU02Protocol.battery, token: token)
        let charge = try await get(k, MU02Protocol.chargeState, token: token)
        let link = try await get(k, MU02Protocol.connection, token: token)
        batteryValid = valid[0] == 1
        battery = Int(level[0])
        chargeState = charge[0]
        connection = link[0]
    }

    private func applyLighting(_ value: UInt8, _ data: [UInt8], update: @escaping @MainActor () -> Void) {
        guard ready else { return }
        enqueue("Applying…") { [self] token in
            try await set(MU02Protocol.rgbMatrixChannel, value, data, token: token)
            try await save(MU02Protocol.rgbMatrixChannel, token: token)
            try check(token)
            update()
            message = "Saved"
        }
    }

    func setLights(_ on: Bool) {
        let target: UInt8 = on ? (lastEffect == 0 ? 1 : lastEffect) : 0
        applyLighting(MU02Protocol.rgbEffect, [target]) { [self] in effect = target }
    }

    func setEffect(_ id: UInt8) {
        lastEffect = id
        applyLighting(MU02Protocol.rgbEffect, [id]) { [self] in effect = id }
    }

    func setBrightness(_ value: Int) {
        let v = UInt8(clamping: value)
        applyLighting(MU02Protocol.rgbBrightness, [v]) { [self] in brightness = Int(v) }
    }

    func setSpeed(_ value: Int) {
        let v = UInt8(clamping: value)
        applyLighting(MU02Protocol.rgbSpeed, [v]) { [self] in speed = Int(v) }
    }

    func setColor(hue h: Int, saturation s: Int) {
        let hv = UInt8(clamping: h), sv = UInt8(clamping: s)
        applyLighting(MU02Protocol.rgbColor, [hv, sv]) { [self] in hue = Int(hv); saturation = Int(sv) }
    }

    func setISOKey(_ option: MU02Protocol.KeyOption) {
        guard ready else { return }
        enqueue("Applying…") { [self] token in
            let key = MU02Protocol.isoKey
            for (layer, code) in [(MU02Protocol.windowsLayer, option.windows), (MU02Protocol.macLayer, option.mac)] {
                _ = try await transact([MU02Protocol.setKeycode, layer, key.row, key.col, UInt8(code >> 8), UInt8(code & 0xFF)], token: token)
            }
            try check(token)
            isoKeyCode = option.mac
            message = "Saved"
        }
    }

    func setSleep(_ index: UInt8) {
        guard ready else { return }
        enqueue("Applying…") { [self] token in
            try await set(MU02Protocol.keyboardChannel, MU02Protocol.sleepTimeout, [index], token: token)
            try await save(MU02Protocol.keyboardChannel, token: token)
            try check(token)
            sleepIndex = index
            message = "Saved"
        }
    }
}

@MainActor
struct MU02View: View {
    @ObservedObject var keyboard: MU02Controller
    var quit: () -> Void
    @Environment(\.colorScheme) private var scheme
    // Held without the @State macro so the app builds with Command Line Tools alone.
    private var brightnessState = State<Double>(initialValue: 0)
    private var speedState = State<Double>(initialValue: 0)
    private var hueState = State<Double>(initialValue: 0)
    private var brightnessDraft: Double {
        get { brightnessState.wrappedValue }
        nonmutating set { brightnessState.wrappedValue = newValue }
    }
    private var speedDraft: Double {
        get { speedState.wrappedValue }
        nonmutating set { speedState.wrappedValue = newValue }
    }
    private var hueDraft: Double {
        get { hueState.wrappedValue }
        nonmutating set { hueState.wrappedValue = newValue }
    }
    private let accent = Color(red: 0.79, green: 0.53, blue: 0.12)
    private var editable: Bool { keyboard.ready && !keyboard.busy }
    private var surface: Color { scheme == .dark ? Color.white.opacity(0.065) : Color.white.opacity(0.85) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerSection
                batterySection
                lightingSection
                effectSection
                settingsSection
                footerSection
            }.padding(20)
        }.scrollIndicators(.hidden)
            .background(scheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color(red: 0.965, green: 0.965, blue: 0.975))
            .onAppear(perform: syncDrafts)
            .onChange(of: keyboard.ready) { _, _ in syncDrafts() }
            .onChange(of: keyboard.brightness) { _, _ in syncDrafts() }
            .onChange(of: keyboard.speed) { _, _ in syncDrafts() }
            .onChange(of: keyboard.hue) { _, _ in syncDrafts() }
    }

    @ViewBuilder private var headerSection: some View {
        HStack(spacing: 7) {
            Image(systemName: "keyboard").foregroundStyle(.secondary)
            Text("Akko MU02").font(.system(size: 14, weight: .semibold))
            Spacer()
            Circle().fill(keyboard.connected ? Color.green : Color.secondary.opacity(0.45)).frame(width: 5, height: 5)
            Text(keyboard.connected ? MU02Protocol.connectionLabel(keyboard.connection) : "Not connected")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var batterySection: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(keyboard.batteryText)
                    .font(.system(size: 38, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(keyboard.batteryValid ? keyboard.chargeLabel : "Waiting for the battery reading")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: keyboard.chargeState != 0 ? "powerplug.fill" : batterySymbol)
                .font(.system(size: 24, weight: .light)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var lightingSection: some View {
        Divider().opacity(0.6)
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Lighting").font(.system(size: 15, weight: .semibold))
                Text(keyboard.ready ? (keyboard.lightsOn ? "On" : "Off") : "Waiting for keyboard")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Button { keyboard.setLights(!keyboard.lightsOn) } label: {
                Image(systemName: keyboard.lightsOn ? "lightbulb.fill" : "lightbulb")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(keyboard.lightsOn ? accent : Color.secondary)
                    .frame(width: 44, height: 44)
                    .background(keyboard.lightsOn ? accent.opacity(0.14) : surface, in: Circle())
            }.buttonStyle(.plain).disabled(!editable)
                .help(keyboard.lightsOn ? "Turn lighting off" : "Turn lighting on")
        }
        slider("Brightness", value: brightnessState.projectedValue, range: 0...255) { keyboard.setBrightness(Int($0)) }
        slider("Speed", value: speedState.projectedValue, range: 0...255) { keyboard.setSpeed(Int($0)) }
        VStack(alignment: .leading, spacing: 8) {
            Text("Colour").font(.system(size: 12, weight: .medium))
            HStack(spacing: 10) {
                Slider(value: hueState.projectedValue, in: 0...255, onEditingChanged: { editing in
                    if !editing { keyboard.setColor(hue: Int(hueDraft), saturation: 255) }
                }).disabled(!editable || !keyboard.lightsOn)
                Circle().fill(Color(hue: hueDraft / 255, saturation: 0.8, brightness: 0.95)).frame(width: 16, height: 16)
                Button("White") { keyboard.setColor(hue: Int(hueDraft), saturation: 0) }
                    .font(.system(size: 11)).disabled(!editable || !keyboard.lightsOn)
            }
        }
    }

    @ViewBuilder private var effectSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Effect").font(.system(size: 12, weight: .medium))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(MU02Protocol.effects) { effect in
                    let selected = keyboard.effect == effect.id
                    Button { keyboard.setEffect(effect.id) } label: {
                        Text(effect.name).font(.system(size: 11, weight: selected ? .semibold : .regular))
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                            .background(selected ? accent.opacity(0.12) : surface, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? accent.opacity(0.65) : Color.primary.opacity(0.06)))
                    }.buttonStyle(.plain).disabled(!editable)
                }
            }
        }
    }

    @ViewBuilder private var settingsSection: some View {
        Divider().opacity(0.6)
        HStack {
            Text("Sleep on battery after").font(.system(size: 12, weight: .medium))
            Spacer()
            Picker("", selection: Binding(get: { keyboard.sleepIndex }, set: { keyboard.setSleep($0) })) {
                ForEach(MU02Protocol.sleepOptions) { option in
                    Text(option.label).tag(option.id)
                }
            }.labelsHidden().frame(width: 110).disabled(!editable)
        }
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Key next to Z").font(.system(size: 12, weight: .medium))
                Text("Applies to the Windows and Mac layouts").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: Binding(
                get: { MU02Protocol.isoKeyOption(mac: keyboard.isoKeyCode)?.id ?? "custom" },
                set: { id in if let option = MU02Protocol.isoKeyOptions.first(where: { $0.id == id }) { keyboard.setISOKey(option) } }
            )) {
                ForEach(MU02Protocol.isoKeyOptions) { option in Text(option.label).tag(option.id) }
                if MU02Protocol.isoKeyOption(mac: keyboard.isoKeyCode) == nil { Text("Custom").tag("custom") }
            }.labelsHidden().frame(width: 140).disabled(!editable)
        }
    }

    @ViewBuilder private var footerSection: some View {
        HStack(spacing: 8) {
            Text(keyboard.message).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 4)
            Button { keyboard.refresh() } label: { Image(systemName: "arrow.clockwise").frame(width: 24, height: 24) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Refresh").disabled(keyboard.busy)
            Button(action: quit) { Image(systemName: "power").frame(width: 24, height: 24) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Quit")
        }.frame(minHeight: 26)
    }

    private var batterySymbol: String {
        guard let battery = keyboard.battery, keyboard.batteryValid else { return "battery.0percent" }
        switch battery {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private func syncDrafts() {
        brightnessDraft = Double(keyboard.brightness)
        speedDraft = Double(keyboard.speed)
        hueDraft = Double(keyboard.hue)
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, commit: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(keyboard.ready ? "\(Int(value.wrappedValue * 100 / 255))%" : "—")
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, onEditingChanged: { editing in
                if !editing { commit(value.wrappedValue) }
            }).disabled(!editable || !keyboard.lightsOn)
        }
    }
}

func testMU02Protocol() {
    let request = MU02Protocol.packet([MU02Protocol.customGetValue, 0, MU02Protocol.battery])
    precondition(request.count == 32 && request[0] == 0x08 && request[2] == 2)
    var reply = request; reply[3] = 87
    precondition(MU02Protocol.matches(reply, request))
    var other = request; other[2] = MU02Protocol.connection
    precondition(!MU02Protocol.matches(other, request))
    let version = MU02Protocol.packet([MU02Protocol.getProtocolVersion])
    precondition(MU02Protocol.matches(MU02Protocol.packet([0x01, 0x00, 0x0D]), version))
    precondition(MU02Protocol.sleepOptions.count == 8 && Set(MU02Protocol.sleepOptions.map { $0.id }).count == 8)
    precondition(MU02Protocol.connectionLabel(6) == "2.4G")
    precondition(Set(MU02Protocol.isoKeyOptions.map { $0.id }).count == MU02Protocol.isoKeyOptions.count)
    precondition(MU02Protocol.isoKeyOption(mac: 0x0064)?.id == "default")
    let getKey = MU02Protocol.packet([MU02Protocol.getKeycode, 2, 4, 1])
    precondition(MU02Protocol.matches(MU02Protocol.packet([0x04, 2, 4, 1, 0x00, 0x64]), getKey))
    print("PASS: MU02 VIA framing, reply matching and option tables")
}

/// Over Bluetooth the MU02 exposes no VIA channel, only keyboard/media/mouse. macOS still
/// reads its battery level (BLE Battery Service) and publishes it in the I/O Registry as
/// "BatteryPercent", so the app can show that without talking to the keyboard.
enum MU02Bluetooth {
    static func batteryPercent() -> Int? {
        guard let matching = IOServiceMatching("IOHIDDevice") as NSMutableDictionary? else { return nil }
        matching[kIOHIDVendorIDKey] = MU02Protocol.vendorID
        matching[kIOHIDProductIDKey] = MU02Protocol.productID
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }

        var result: Int?
        var service = IOIteratorNext(iterator)
        while service != 0 {
            if result == nil && isBluetooth(service) {
                result = findBatteryPercent(service)
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        return result
    }

    private static func isBluetooth(_ service: io_registry_entry_t) -> Bool {
        let value = IORegistryEntryCreateCFProperty(service, kIOHIDTransportKey as CFString, kCFAllocatorDefault, 0)
        guard let transport = value?.takeRetainedValue() as? String else { return false }
        return transport.contains("Bluetooth")
    }

    private static func findBatteryPercent(_ service: io_registry_entry_t) -> Int? {
        let key = "BatteryPercent" as CFString
        let down = IOOptionBits(kIORegistryIterateRecursively)
        let up = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        for options in [down, up] {
            if let number = IORegistryEntrySearchCFProperty(service, kIOServicePlane, key, kCFAllocatorDefault, options) as? NSNumber {
                let percent = number.intValue
                if percent >= 0 && percent <= 100 { return percent }
            }
        }
        return nil
    }
}
