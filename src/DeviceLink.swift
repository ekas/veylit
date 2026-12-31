// ⌃⌥O: opens the page in your browser on a running simulator, or on a phone plugged in by cable.
// It uses the tools that come with Xcode and Android Studio, so there's nothing to install on the phone.
// A simulator shares this Mac's network and gets the link as it is. A phone gets this Mac's address.

import AppKit

enum DeviceLink {
    enum Kind: Int, Comparable {
        case simulator, emulator, iPhone, android
        static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
        var isPhone: Bool { self == .iPhone || self == .android }
    }
    struct Device: Equatable { let kind: Kind, id: String, name: String }

    // MARK: finding one

    /// `simctl list devices booted -j`, newest iOS first.
    static func simulators(_ json: Data) -> [Device] {
        struct List: Decodable { struct Sim: Decodable { let udid: String, name: String, state: String }; let devices: [String: [Sim]] }
        guard let list = try? JSONDecoder().decode(List.self, from: json) else { return [] }
        return list.devices.filter { $0.key.contains("SimRuntime.iOS") }
            .sorted { $0.key.compare($1.key, options: .numeric) == .orderedDescending }
            .flatMap(\.value).filter { $0.state == "Booted" }.map { Device(kind: .simulator, id: $0.udid, name: $0.name) }
    }

    /// `devicectl list devices`: iPhones and iPads on a cable. Newer versions of Xcode keep the same facts under other names.
    static func iPhones(_ json: Data) -> [Device] {
        guard let top = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let list = (top["result"] as? [String: Any])?["devices"] as? [[String: Any]] else { return [] }
        return list.compactMap { d in
            let new = d["properties"] as? [String: Any]
            func part(_ name: String, _ old: String) -> [String: Any] { (new?[name] ?? d[old]) as? [String: Any] ?? [:] }
            let hardware = part("hardware", "hardwareProperties"), link = part("connection", "connectionProperties")
            guard let id = d["identifier"] as? String, hardware["platform"] as? String == "iOS", hardware["reality"] as? String == "physical",
                  link["transportType"] as? String == "wired", link["pairingState"] as? String == "paired" else { return nil }
            return Device(kind: .iPhone, id: id, name: part("state", "deviceProperties")["name"] as? String ?? hardware["deviceType"] as? String ?? "iPhone")
        }
    }

    /// `adb devices -l`: emulators, and phones on a cable. `locked` when a phone hasn't allowed this Mac yet.
    static func androids(_ text: String) -> (devices: [Device], locked: Bool) {
        var found: [Device] = [], locked = false
        for line in text.split(separator: "\n").dropFirst() {
            let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.count > 1 else { continue }
            let emulator = words[0].hasPrefix("emulator-")
            if words[1] == "unauthorized" { locked = true }
            guard words[1] == "device", emulator || words.contains(where: { $0.hasPrefix("usb:") }) else { continue }
            let model = words.first { $0.hasPrefix("model:") }?.dropFirst(6).replacingOccurrences(of: "_", with: " ")
            found.append(Device(kind: emulator ? .emulator : .android, id: words[0], name: emulator ? "Android emulator" : model ?? "Android phone"))
        }
        return (found, locked)
    }

    /// A simulator before a phone, since one that's running is the one being worked on.
    static func first(_ all: [Device]) -> Device? { all.min { $0.kind < $1.kind } }

    // MARK: opening the page

    /// The address that reaches this Mac from there. A page that isn't on this Mac goes as it is.
    static func link(_ raw: String, on kind: Kind, address: String?) -> URL? {
        guard let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        guard LocalLink.swap(raw, for: "127.0.0.1") != nil else { return url }
        switch kind {
        case .simulator: return url
        case .emulator: return LocalLink.swap(raw, for: "10.0.2.2")   // how an Android emulator reaches the Mac it runs on
        case .iPhone, .android: return address.flatMap { LocalLink.swap(raw, for: $0) }
        }
    }

    static func command(_ url: URL, on d: Device) -> [String] {
        let s = url.absoluteString
        switch d.kind {
        case .simulator: return ["openurl", d.id, s]
        case .iPhone: return ["device", "process", "openURL", "--timeout", "20", "--device", d.id, s]
        // adb hands this to a shell on the phone, so the link is quoted for it.
        case .emulator, .android: return ["-s", d.id, "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", "'" + s.replacingOccurrences(of: "'", with: "%27") + "'"]
        }
    }

    /// Older versions of Xcode can't open a link in whichever browser the phone uses, only in Safari.
    static func olderCommand(_ url: URL, on d: Device) -> [String] {
        ["device", "process", "launch", "--timeout", "20", "--device", d.id, "--payload-url", url.absoluteString, "com.apple.mobilesafari"]
    }
    static func isUnknownCommand(_ said: String) -> Bool { said.contains("Unexpected argument") || said.contains("Unknown option") }

    /// Why it didn't open, short enough for the closed island.
    static func reason(_ said: String) -> String {
        let s = said.lowercased()
        if s.contains("preflight checks") { return "The phone is blocking its browser" }   // Screen Time, or an app locked with Face ID
        if s.contains("developer mode") { return "Turn on Developer Mode on it" }
        if s.contains("unlocked") || s.contains("locked") { return "Unlock it and try again" }
        return "Check that it's on and unlocked"
    }

    // MARK: the tools

    struct Tools {
        var simctl: String?, devicectl: String?, adb: String?

        /// Asks where Xcode is, and never runs `xcrun`, which offers to install things when there's no Xcode.
        static func find() -> Tools {
            func real(_ path: String) -> String? { FileManager.default.isExecutableFile(atPath: path) ? path : nil }
            let xcode = run("/usr/bin/xcode-select", ["-p"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
            let android = [NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb", "/opt/homebrew/bin/adb", "/usr/local/bin/adb"]
            return Tools(simctl: real(xcode + "/usr/bin/simctl"), devicectl: real(xcode + "/usr/bin/devicectl"), adb: android.lazy.compactMap(real).first)
        }
        func path(for kind: Kind) -> String? {
            switch kind { case .simulator: simctl; case .iPhone: devicectl; case .emulator, .android: adb }
        }
    }

    /// Output goes to files: adb can leave a helper running, which would hold a pipe open for good.
    static func run(_ tool: String, _ args: [String], seconds: Double = 25) -> (ok: Bool, out: String, err: String) {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent("veylit-run-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out"), err = dir.appendingPathComponent("err")
        guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil,
              fm.createFile(atPath: out.path, contents: nil), fm.createFile(atPath: err.path, contents: nil),
              let o = try? FileHandle(forWritingTo: out), let e = try? FileHandle(forWritingTo: err) else { return (false, "", "") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        p.standardInput = FileHandle.nullDevice; p.standardOutput = o; p.standardError = e
        do { try p.run() } catch { return (false, "", "") }
        let limit = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: limit)
        p.waitUntilExit(); limit.cancel()
        func read(_ u: URL) -> String { (try? Data(contentsOf: u)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
        return (p.terminationStatus == 0, read(out), read(err))
    }

    /// Asks all three at once; each takes about a second.
    static func search(_ tools: Tools) async -> (devices: [Device], locked: Bool) {
        async let sims = Task.detached { tools.simctl.map { simulators(Data(run($0, ["list", "devices", "booted", "-j"]).out.utf8)) } ?? [] }.value
        async let phones = Task.detached { () -> [Device] in
            guard let tool = tools.devicectl else { return [] }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("veylit-devices-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            _ = run(tool, ["list", "devices", "--timeout", "5", "--json-output", file.path])
            return (try? Data(contentsOf: file)).map(iPhones) ?? []
        }.value
        async let others = Task.detached { androids(tools.adb.map { run($0, ["devices", "-l"]).out } ?? "") }.value
        let (a, b, c) = await (sims, phones, others)
        return (a + b + c.devices, c.locked)
    }

    // MARK: the shortcut

    /// Finds a device and opens the page there. Returns what to tell you.
    static func send(_ raw: String, address: String?) async -> (title: String, detail: String) {
        let tools = Tools.find()
        let found = await search(tools)
        guard let device = first(found.devices), let tool = tools.path(for: device.kind) else {
            return found.locked ? ("Your phone hasn't allowed this Mac", "Accept USB debugging on it") : ("No simulator or phone found", "Start one, or plug in your phone")
        }
        let local = LocalLink.swap(raw, for: "127.0.0.1")
        if local != nil, device.kind.isPhone, address == nil { return ("No network address", "Connect to Wi-Fi or Ethernet first") }
        guard let url = link(raw, on: device.kind, address: address) else { return ("No page to open", "Open your localhost page first") }
        if let local {
            let port = LocalLink.port(of: local), to = device.kind.isPhone ? address ?? "" : "127.0.0.1"
            switch await Task.detached(operation: { LocalLink.reach(address: to, port: port) }).value {
            case .nothing: return ("Nothing is running", "No answer on port \(port)")
            case .onlyThisMac where device.kind.isPhone: return ("Your phone can't open this yet", "Your server only answers this Mac")
            default: break
            }
        }
        let r = await Task.detached {
            let r = run(tool, command(url, on: device))
            return device.kind == .iPhone && !r.ok && isUnknownCommand(r.err) ? run(tool, olderCommand(url, on: device)) : r
        }.value
        return r.ok ? ("Opened on \(device.name)", LocalLink.short(url)) : ("Couldn't open it on \(device.name)", reason(r.err + r.out))
    }
}
