// Battery Care: when it speaks up, and reading what macOS reports. Run with scripts/test.sh.
import Foundation
import AppKit

@MainActor
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); exit(1) }
}

@MainActor
func runTests() {
    // Low, on battery
    var a = BatteryAlerts()
    func on(_ level: Int, low: Int = 20, high: Int? = 80) -> BatteryAlerts.Alert? { a.check(level: level, plugged: false, charging: false, low: low, high: high) }
    func charging(_ level: Int, high: Int? = 80) -> BatteryAlerts.Alert? { a.check(level: level, plugged: true, charging: true, low: 20, high: high) }
    func held(_ level: Int, high: Int? = 80) -> BatteryAlerts.Alert? { a.check(level: level, plugged: true, charging: false, low: 20, high: high) }
    check(on(21) == nil && on(20) == .low, "speaks up at the low level")
    check(on(20) == nil && on(21) == nil && on(20) == nil && on(12) == nil, "once, even when the reading wavers")
    check(charging(15) == nil && on(15) == .low, "again after a charge that wasn't enough")

    // Charged enough
    a = BatteryAlerts()
    check(charging(79) == nil && charging(80) == .high, "speaks up when the charge reaches the level")
    check(charging(79) == nil && charging(80) == nil && charging(95) == nil, "once for each charge")
    check(on(79) == nil && charging(80) == .high, "again after some time on battery")
    a = BatteryAlerts()
    check(charging(90) == nil, "starting up above the level isn't news")
    check(on(88) == nil && charging(89) == nil, "nor is plugging in above it")
    a = BatteryAlerts()
    check(charging(79) == nil && held(80) == nil, "quiet when macOS stops at its own limit")
    a = BatteryAlerts()
    check(charging(79, high: nil) == nil && charging(100, high: nil) == nil, "quiet when it's turned off")
    a = BatteryAlerts()
    check(charging(82, high: 90) == nil && charging(82, high: 85) == nil && charging(82, high: 80) == nil, "stepping through levels in Settings says nothing")
    check(on(35) == nil && on(35, low: 30) == nil && on(35, low: 40) == nil, "for the low level too")
    a = BatteryAlerts()
    check(on(10, high: nil) == .low, "starting up already low is worth a word")

    // What macOS reports
    let sample = "{\"SPPowerDataType\":[{\"_name\":\"other\"},{\"sppower_battery_health_info\":{\"sppower_battery_cycle_count\":322,\"sppower_battery_health\":\"Good\",\"sppower_battery_health_maximum_capacity\":\"86\u{a0}%\"}}]}"
    let health = BatteryHealth(profile: Data(sample.utf8))
    check(health?.capacity == 86 && health?.cycles == 322 && health?.condition == "Normal", "reads capacity, cycles and condition")
    let older = BatteryHealth(profile: Data("{\"SPPowerDataType\":[{\"sppower_battery_health_info\":{\"sppower_battery_cycle_count\":5}}]}".utf8))
    check(older?.cycles == 5 && older?.capacity == nil, "copes with Macs that don't report a capacity")
    check(BatteryHealth(profile: Data("{\"SPPowerDataType\":[]}".utf8)) == nil && BatteryHealth(profile: Data()) == nil, "no battery, no health")

    // Words
    check(BatteryCare.detail(plugged: false, charging: false, minutes: 320) == "On battery · 5 h 20 min left", "time left")
    check(BatteryCare.detail(plugged: true, charging: true, minutes: 45) == "Charging · full in 45 min", "time to full")
    check(BatteryCare.detail(plugged: true, charging: false, minutes: nil) == "Connected to power", "held at a limit")
    check(BatteryCare.detail(plugged: false, charging: false, minutes: 120) == "On battery · 2 h left", "whole hours")

    // The alert that shows
    let sys = SystemModel.shared, live = LiveCenter.shared
    let saved = ["batteryLow", "batteryLowLevel", "batteryHigh", "batteryHighLevel"].map { ($0, P.defaults.object(forKey: $0)) }
    saved.forEach { P.set(nil, $0.0) }
    live.notices.removeAll()
    sys.hasBattery = true; sys.plugged = true; sys.charging = true; sys.batteryLevel = 70
    BatteryCare.shared.tick(); sys.batteryLevel = 85; BatteryCare.shared.tick()
    check(live.notices.isEmpty, "charged enough is off until it's turned on")
    P.set(true, "batteryHigh"); sys.batteryLevel = 70
    BatteryCare.shared.tick(); sys.batteryLevel = 80; BatteryCare.shared.tick(); BatteryCare.shared.tick()
    check(live.notices.count == 1 && live.notices[0].kind == "charged" && live.notices[0].title == "Charged to 80%", "says so once when it's on")
    sys.plugged = false; sys.charging = false; sys.batteryLevel = 20; BatteryCare.shared.tick()
    check(live.notices.count == 2 && live.notices[0].title == "Battery at 20%", "low still works as before")
    sys.batteryLevel = 60; BatteryCare.shared.tick(); P.set(false, "batteryLow"); sys.batteryLevel = 20; BatteryCare.shared.tick()
    check(live.notices.count == 2, "low can be turned off")
    saved.forEach { P.set($0.1, $0.0) }

    // The card has room for it
    let devices = DevicesModel.shared
    devices.devices = []
    check(devices.cardHeight == 46 + 4 + BatteryCareStrip.height, "the Devices card makes room for the battery strip")
    sys.hasBattery = false
    check(devices.cardHeight == 46, "and not on a Mac without a battery")

    print("PASS: battery alerts, health, wording, settings, card size")
}

MainActor.assumeIsolated { runTests() }
