// Battery Care: how worn this Mac's battery is, how long it will last, and a
// quiet word when it's running low or has charged as far as you asked.
//
// Veylit doesn't stop the charging. macOS has a charge limit of its own and no
// public way for apps to set it, so Settings links to it instead.

import AppKit
import SwiftUI
import Observation

extension P {
    static var batteryLow: Bool { bool("batteryLow", true) }
    static var batteryLowLevel: Int { Int(double("batteryLowLevel", 20)) }
    static var batteryHigh: Bool { bool("batteryHigh", false) }
    static var batteryHighLevel: Int { Int(double("batteryHighLevel", 80)) }
}

/// How the battery is holding up, as macOS judges it.
struct BatteryHealth: Equatable, Sendable {
    /// What a full charge holds now, compared with when the battery was new.
    var capacity: Int?
    var cycles: Int?
    var condition: String?

    /// Reads `system_profiler SPPowerDataType -json`, the public place macOS reports the capacity left.
    init?(profile: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: profile) as? [String: Any],
              let sections = root["SPPowerDataType"] as? [[String: Any]],
              let info = sections.lazy.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first else { return nil }
        // "86%", or "86 %" with a hard space in some languages.
        capacity = (info["sppower_battery_health_maximum_capacity"] as? String).flatMap { Int($0.filter(\.isNumber)) }
        cycles = info["sppower_battery_cycle_count"] as? Int
        // System Settings calls a good battery "Normal", so Veylit does too.
        condition = (info["sppower_battery_health"] as? String).map { $0 == "Good" ? "Normal" : $0 }
    }

    static func read() async -> BatteryHealth? {
        await Task.detached(priority: .utility) {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            p.arguments = ["SPPowerDataType", "-json"]
            p.standardOutput = out; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return nil }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return BatteryHealth(profile: data)
        }.value
    }
}

/// Decides when a charge level is worth a word, once each time it's reached.
struct BatteryAlerts {
    enum Alert: Equatable { case low, high }

    private var saidLow = false
    /// The charge has been below the high level since the last alert, so reaching it is news.
    private var wasBelow = false
    private var levels: (low: Int, high: Int?)?

    /// - Parameter high: the level to speak up at while charging, or nil for never.
    mutating func check(level: Int, plugged: Bool, charging: Bool, low: Int, high: Int?) -> Alert? {
        // Plugging in above the level, or stepping through levels in Settings, isn't news.
        if levels == nil || levels?.high != high { wasBelow = high.map { level < $0 } ?? false }
        if let levels, levels.low != low { saidLow = level <= low }
        levels = (low, high)

        // The charge wavers by a point or two, so only a real change starts over.
        if plugged || level > low + 3 { saidLow = false }
        if let high {
            if level < high - 3 || (!plugged && level < high) { wasBelow = true }
            if !plugged && level >= high { wasBelow = false }
        }

        if !plugged, level <= low, !saidLow { saidLow = true; return .low }
        if let high, charging, level >= high, wasBelow { wasBelow = false; return .high }
        return nil
    }
}

@MainActor @Observable
final class BatteryCare {
    static let shared = BatteryCare()
    var health: BatteryHealth?
    /// Until empty, or until full while charging. Nil while macOS is still working it out.
    var minutes: Int?

    @ObservationIgnored private var alerts = BatteryAlerts()
    @ObservationIgnored private var lastRead = Date.distantPast

    /// Health changes over weeks, so it's read when someone looks, at most once an hour.
    func refreshHealth() {
        guard Date().timeIntervalSince(lastRead) > 3600 else { return }
        lastRead = Date()
        Task {
            let found = await BatteryHealth.read()
            if let found, health != found { health = found }
            if found == nil { lastRead = .distantPast }
        }
    }

    /// Called once a second by the app clock.
    func tick() {
        let sys = SystemModel.shared
        guard sys.hasBattery else { return }
        switch alerts.check(level: sys.batteryLevel, plugged: sys.plugged, charging: sys.charging,
                            low: P.batteryLowLevel, high: P.batteryHigh ? P.batteryHighLevel : nil) {
        case .low:
            LivingLight.shared.moment(warm: true)
            if P.batteryLow { LiveCenter.shared.post(title: "Battery at \(sys.batteryLevel)%", detail: "Connect power when it suits you.", kind: "battery") }
        case .high:
            LiveCenter.shared.post(title: "Charged to \(sys.batteryLevel)%", detail: "Unplug when it suits you.", kind: "charged")
        case nil: break
        }
    }

    /// Such as "On battery · 5 h 20 min left".
    static func detail(plugged: Bool, charging: Bool, minutes: Int?) -> String {
        let time = minutes.map { m in m < 60 ? "\(m) min" : (m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min") }
        if charging { return "Charging" + (time.map { " · full in \($0)" } ?? "") }
        if plugged { return "Connected to power" }
        return "On battery" + (time.map { " · \($0) left" } ?? "")
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") { NSWorkspace.shared.open(url) }
    }
}

// MARK: - Views

/// Health, cycles and condition, under this Mac in the Devices card.
struct BatteryCareStrip: View {
    static let height: CGFloat = 46
    var body: some View {
        let health = BatteryCare.shared.health
        HStack(spacing: 6) {
            cell("Health", health?.capacity.map { "\($0)%" })
            cell("Cycles", health?.cycles.map { "\($0)" })
            cell("Condition", health?.condition)
        }
        .frame(height: Self.height)
        .onAppear { BatteryCare.shared.refreshHealth() }
    }

    private func cell(_ label: String, _ value: String?) -> some View {
        VStack(spacing: 1) {
            Text(value ?? "—").font(.system(size: 13, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(value == nil ? Ink.tertiary : Ink.primary)
            Text(label).font(.system(size: 11)).foregroundStyle(Ink.tertiary)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Ink.well))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery \(label.lowercased()) \(value ?? "unknown")")
    }
}

/// This Mac's battery, in Settings › Devices.
struct BatteryCareSettings: View {
    @AppStorage("batteryLow") private var low = true
    @AppStorage("batteryLowLevel") private var lowLevel = 20.0
    @AppStorage("batteryHigh") private var high = false
    @AppStorage("batteryHighLevel") private var highLevel = 80.0
    var body: some View {
        let care = BatteryCare.shared, sys = SystemModel.shared
        if sys.hasBattery {
            Section {
                row("Charge", "\(sys.batteryLevel)% · " + BatteryCare.detail(plugged: sys.plugged, charging: sys.charging, minutes: care.minutes))
                row("Maximum capacity", care.health?.capacity.map { "\($0)%" })
                row("Charge cycles", care.health?.cycles.map { "\($0)" })
                row("Condition", care.health?.condition)
            } header: {
                Text("This Mac's battery")
            } footer: {
                Text("Maximum capacity is what a full charge holds now, compared with when the battery was new.").font(.caption).foregroundStyle(.secondary)
            }
            .onAppear { care.refreshHealth() }
            Section {
                Toggle("Tell me when the battery is low", isOn: $low)
                if low { Stepper("At \(Int(lowLevel))%", value: $lowLevel, in: 5...45, step: 5) }
                Toggle("Tell me when it has charged enough", isOn: $high)
                if high { Stepper("At \(Int(highLevel))%", value: $highLevel, in: 60...95, step: 5) }
                Button("Charge Limit in System Settings…") { BatteryCare.openSystemSettings() }
            } header: {
                Text("Battery Care")
            } footer: {
                Text("Batteries last longer when they aren't kept full. Newer versions of macOS can stop charging at a limit by themselves; Veylit can only remind you.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ label: String, _ value: String?) -> some View {
        LabeledContent(label) { Text(value ?? "—").foregroundStyle(.secondary).monospacedDigit() }
    }
}
