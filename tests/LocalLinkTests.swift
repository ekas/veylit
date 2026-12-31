// ⌃⌥L and ⌃⌥O: which links change, which address goes in, whether another device could open it, and which device gets it. Run with scripts/test.sh.
import Foundation
import AppKit

func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); exit(1) }
}

/// A server on a free port that answers only on `host`.
func listen(on host: String) -> (socket: Int32, port: UInt16) {
    let s = socket(AF_INET, SOCK_STREAM, 0)
    var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr(host)
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    let ok = withUnsafeMutablePointer(to: &a) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, size) == 0 && Darwin.listen(s, 4) == 0 && getsockname(s, $0, &size) == 0 }
    }
    check(ok, "a test server on \(host)")
    return (s, UInt16(bigEndian: a.sin_port))
}

func runTests() {
    func swap(_ s: String) -> String? { LocalLink.swap(s, for: "192.168.1.20")?.absoluteString }
    check(swap("http://localhost:3000") == "http://192.168.1.20:3000", "localhost")
    check(swap("http://localhost:3000/a%20b/?q=x%26y&u=http%3A%2F%2Flocalhost#top") == "http://192.168.1.20:3000/a%20b/?q=x%26y&u=http%3A%2F%2Flocalhost#top", "the rest of the link is left alone")
    check(swap("https://LOCALHOST/") == "https://192.168.1.20/", "https, no port, capitals")
    check(swap("http://127.0.0.1:8080/x") == "http://192.168.1.20:8080/x" && swap("http://127.0.1.1:80/") != nil, "127.x")
    check(swap("http://[::1]:5173/") == "http://192.168.1.20:5173/", "IPv6")
    check(swap("http://0.0.0.0:8000/") == "http://192.168.1.20:8000/" && swap("http://app.localhost:3000/") == "http://192.168.1.20:3000/", "other names for this Mac")
    for other in ["https://example.com/", "http://localhost.example.com/", "http://notlocalhost:3000/", "http://127.example.com/", "http://192.168.1.9:3000/",
                  "chrome://newtab/", "file:///Users/me/index.html", "about:blank", "", "missing value"] {
        check(swap(other) == nil, "leaves \(other) alone")
    }

    func net(_ name: String, _ address: String) -> DropNetwork.Interface { .init(name: name, address: address, broadcast: nil) }
    check(LocalLink.address(in: [net("en0", "192.168.1.20"), net("en5", "10.0.0.4")]) == "192.168.1.20", "the first network")
    check(LocalLink.address(in: [net("en0", "169.254.3.4"), net("en5", "10.0.0.4")]) == "10.0.0.4", "skips an address no network gave out")
    check(LocalLink.address(in: []) == nil, "no network")

    check(LocalLink.browser(front: "com.apple.Safari", running: ["com.apple.Safari", "com.google.Chrome"]) == "com.apple.Safari", "the browser in front")
    check(LocalLink.browser(front: "com.apple.finder", running: ["com.apple.finder", "com.google.Chrome"]) == "com.google.Chrome", "or one behind")
    check(LocalLink.browser(front: "com.apple.finder", running: ["com.apple.finder"]) == nil, "or none")
    check(LocalLink.script(for: "com.google.Chrome")?.contains("active tab") == true && LocalLink.script(for: "com.apple.Safari")?.contains("current tab") == true, "asks each browser its own way")
    check(LocalLink.script(for: "com.evil\" to quit") == nil, "never scripts anything else")

    // The button in the island
    check(LocalLink.isLocal(.address("http://localhost:3000/cart")) && LocalLink.isLocal(.address("https://127.0.0.1/")), "the button shows on a localhost page")
    check(!LocalLink.isLocal(.address("https://example.com/?next=http://localhost:3000")) && !LocalLink.isLocal(.refused) && !LocalLink.isLocal(.none), "and nowhere else")
    check(LocalLink.access("app.veylit.no-such-browser") == .closed && LocalLink.access("com.apple.finder") == .closed, "asks about browsers and nothing else")
    check(LocalLink.access(status: 0) == .allowed && LocalLink.access(status: -1743) == .refused && LocalLink.access(status: -1744) == .notAsked && LocalLink.access(status: -600) == .closed, "what macOS says about access")
    let before = P.defaults.object(forKey: "linkButton")
    P.defaults.removeObject(forKey: "linkButton"); check(P.linkButton, "the button is on to begin with")
    P.set(false, "linkButton")
    MainActor.assumeIsolated { IslandModel.shared.localPage = true; LocalLink.look(); check(!IslandModel.shared.localPage, "turned off, it goes away without asking the browser") }
    P.defaults.set(before, forKey: "linkButton")

    // Real servers, on this Mac only
    let own = listen(on: "127.0.0.1")
    check(LocalLink.reach(address: "127.0.0.1", port: own.port) == .open, "finds a server")
    if let address = LocalLink.address() {
        check(LocalLink.reach(address: address, port: own.port) == .onlyThisMac, "notices a server that answers only this Mac")
        let all = listen(on: "0.0.0.0")
        check(LocalLink.reach(address: address, port: all.port) == .open, "and one that answers everyone")
        close(all.socket)
    } else { print("  skip (no network) reaching this Mac by its address") }
    close(own.socket)
    check(LocalLink.reach(address: "127.0.0.1", port: own.port) == .nothing, "and when nothing is running")

    let u = URL(string: "http://192.168.1.20:3000/cart")!
    check(LocalLink.words(.open, url: u).detail == "192.168.1.20:3000/cart" && LocalLink.words(.nothing, url: u).detail.contains("3000"), "says what was copied")
    check(LocalLink.port(of: URL(string: "https://a/")!) == 443 && LocalLink.port(of: URL(string: "http://a/")!) == 80, "usual ports")
    // ⌃⌥O: finding a simulator or phone, from what the tools print
    typealias D = DeviceLink
    let sims = D.simulators(Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-9-3":[{"udid":"OLD","name":"iPhone 6","state":"Booted"}],"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[{"udid":"OFF","name":"iPad","state":"Shutdown"},{"udid":"NEW","name":"iPhone 18","state":"Booted"}],"com.apple.CoreSimulator.SimRuntime.watchOS-11-2":[{"udid":"W","name":"Watch","state":"Booted"}]}}"#.utf8))
    check(sims.map(\.id) == ["NEW", "OLD"], "running iOS simulators, newest first")
    check(D.simulators(Data()).isEmpty && D.iPhones(Data("[]".utf8)).isEmpty, "nothing from tools that say nothing")

    func phone(_ id: String, _ transport: String, reality: String = "physical", platform: String = "iOS") -> String {
        #"{"identifier":"\#(id)","properties":{"hardware":{"platform":"\#(platform)","reality":"\#(reality)","deviceType":"iPhone"},"connection":{"transportType":"\#(transport)","pairingState":"paired"},"state":{"name":"My iPhone"}}}"#
    }
    let old = #"{"identifier":"OLDXCODE","hardwareProperties":{"platform":"iOS","reality":"physical","deviceType":"iPhone"},"connectionProperties":{"transportType":"wired","pairingState":"paired"},"deviceProperties":{"name":"Old"}}"#
    let list = [phone("WIFI", "localNetwork"), phone("CABLE", "wired"), phone("SIM", "sameMachine", reality: "simulated"), phone("WATCH", "wired", platform: "watchOS"), old]
    let phones = D.iPhones(Data(#"{"result":{"devices":[\#(list.joined(separator: ","))]}}"#.utf8))
    check(phones.map(\.id) == ["CABLE", "OLDXCODE"] && phones[0].name == "My iPhone", "only iPhones on a cable, in both of Xcode's formats")

    let adb = D.androids("List of devices attached\nR5C device usb:1-1 product:x model:Pixel_9 device:y transport_id:1\n192.168.1.7:5555 device product:x model:Pixel_8 transport_id:2\nemulator-5554 device product:sdk model:sdk_gphone64 transport_id:3\nABC unauthorized usb:1-2 transport_id:4\n\n")
    check(adb.devices == [D.Device(kind: .android, id: "R5C", name: "Pixel 9"), D.Device(kind: .emulator, id: "emulator-5554", name: "Android emulator")] && adb.locked, "Android on a cable, emulators, and a phone still to say yes")
    check(D.androids("List of devices attached\n\n").devices.isEmpty, "no Android")
    check(D.first(adb.devices + phones + sims)?.id == "NEW" && D.first(adb.devices + phones)?.kind == .emulator && D.first([adb.devices[0]] + phones)?.id == "CABLE" && D.first([]) == nil, "a simulator first, then a phone")

    let page = "http://localhost:3000/a?b=1&c=2"
    func to(_ k: D.Kind) -> String? { D.link(page, on: k, address: "192.168.1.20")?.absoluteString }
    check(to(.simulator) == page && to(.emulator) == "http://10.0.2.2:3000/a?b=1&c=2" && to(.iPhone) == "http://192.168.1.20:3000/a?b=1&c=2" && to(.android) == to(.iPhone), "each gets an address that reaches this Mac")
    check(D.link("https://example.com/x", on: .iPhone, address: nil)?.absoluteString == "https://example.com/x" && D.link(page, on: .iPhone, address: nil) == nil && D.link("chrome://settings", on: .simulator, address: nil) == nil, "other pages go as they are, and only web pages")
    let nasty = D.command(URL(string: "http://localhost/a'b&c;d")!, on: adb.devices[0]).last!
    check(nasty == "'http://localhost/a%27b&c;d'", "a link can't run anything on the phone")
    let cable = D.Device(kind: .iPhone, id: "CABLE", name: "My iPhone")
    check(D.command(URL(string: page)!, on: cable).suffix(2) == ["CABLE", page] && D.olderCommand(URL(string: page)!, on: cable).contains("--payload-url"), "opens a link on an iPhone")
    check(D.isUnknownCommand("Error: 3 Unexpected arguments: 'a', 'b'") && !D.isUnknownCommand("ERROR: The application failed to launch."), "the older way only when Xcode doesn't know the newer one")
    check(D.reason("Application failed preflight checks").contains("blocking"), "says when the phone won't allow it")
    check(D.reason("could not be, unlocked") == "Unlock it and try again" && D.reason("Developer Mode is disabled").contains("Developer Mode"), "says what to do")
    check(D.run("/bin/echo", ["hi"]).out == "hi\n" && !D.run("/bin/sleep", ["5"], seconds: 0.2).ok && !D.run("/nowhere", []).ok, "runs a tool, and gives up on a stuck one")
    print("PASS: localhost links, addresses, browsers, reaching the server, simulators and phones")
}
runTests()
