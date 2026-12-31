// ⌃⌥L: turns the localhost page in your browser into a link your phone can open.
// http://localhost:3000/cart becomes http://192.168.1.20:3000/cart, ready to paste.
// Once you've let Veylit see your browser's tab, the island has a button for it on localhost pages.
// The browser is asked when you press the keys and when the island opens, and nothing leaves this Mac.

import AppKit
import SwiftUI

extension P { static var linkButton: Bool { bool("linkButton", true) } }

enum LocalLink {
    /// The same link with this Mac's network address in it. nil when the page isn't on this Mac.
    static func swap(_ raw: String, for address: String) -> URL? {
        guard var c = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(c.scheme?.lowercased() ?? ""), let host = c.host, isThisMac(host) else { return nil }
        c.host = address
        return c.url
    }

    static func isThisMac(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "localhost" || h.hasSuffix(".localhost") || h == "::1" || h == "0.0.0.0" { return true }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "127" && parts.allSatisfy { UInt8($0) != nil }
    }

    /// Wi-Fi or Ethernet. 169.254 is what a Mac gives itself when a network didn't, so nothing else can use it.
    static func address(in all: [DropNetwork.Interface] = DropNetwork.interfaces()) -> String? {
        all.first { !$0.address.hasPrefix("169.254.") }?.address
    }

    // MARK: asking the browser

    /// Chrome and its relatives share one way of being asked. Safari has its own.
    private static let chromium = ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "org.chromium.Chromium", "com.brave.Browser",
                                   "com.microsoft.edgemac", "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "ai.perplexity.comet"]
    static let browsers = chromium + ["com.apple.Safari"]

    static func script(for id: String) -> String? {
        guard browsers.contains(id) else { return nil }
        let tab = id == "com.apple.Safari" ? "current tab" : "active tab"
        return "if application id \"\(id)\" is running then tell application id \"\(id)\" to get URL of \(tab) of front window"
    }

    /// The browser you're in, or else one that's open behind.
    static func browser(front: String?, running: Set<String>) -> String? {
        if let front, browsers.contains(front) { return front }
        return browsers.first(where: running.contains)
    }

    enum Page: Equatable { case address(String), refused, none }

    /// Runs outside Veylit, so an unanswered permission question never freezes the app.
    static func page(in id: String, seconds: Double = 120) async -> Page {
        guard let script = script(for: id) else { return .none }
        return await Task.detached(priority: .userInitiated) {
            let r = DeviceLink.run("/usr/bin/osascript", ["-e", script], seconds: seconds)
            if r.err.contains("-1743") { return .refused }
            let said = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
            return r.ok && !said.isEmpty ? .address(said) : .none
        }.value
    }

    /// The browser both the shortcuts and the button ask.
    @MainActor private static func currentBrowser() -> String? {
        browser(front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                running: Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)))
    }

    // MARK: the button in the island

    enum Access: Equatable { case allowed, refused, notAsked, closed }

    /// Whether Veylit may see this browser's tab. Only brings up macOS's question when told to `ask`, and then waits for the answer.
    static func access(_ id: String, ask: Bool = false) -> Access {
        let target = NSAppleEventDescriptor(bundleIdentifier: id)
        guard browsers.contains(id), let desc = target.aeDesc else { return .closed }
        return access(status: AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask))
    }
    static func access(status: OSStatus) -> Access {
        switch status {
        case noErr: return .allowed
        case OSStatus(errAEEventNotPermitted): return .refused
        case -1744: return .notAsked   // errAEEventWouldRequireUserConsent
        default: return .closed        // macOS can only say while the browser is open
        }
    }

    static func isLocal(_ page: Page) -> Bool {
        if case .address(let raw) = page { return swap(raw, for: "127.0.0.1") != nil }
        return false
    }

    @MainActor private static var looking: Task<Void, Never>?

    /// Runs each time the island opens. The last answer stays up meanwhile, so the button doesn't blink.
    @MainActor static func look() {
        looking?.cancel()
        guard P.linkButton, let id = currentBrowser() else { return show(false) }
        looking = Task {
            let ok = await Task.detached(priority: .userInitiated) { access(id) == .allowed }.value
            let local = ok ? isLocal(await page(in: id, seconds: 5)) : false
            if !Task.isCancelled { show(local) }
        }
    }

    @MainActor static func show(_ on: Bool) {
        let model = IslandModel.shared
        guard model.localPage != on else { return }
        withAnimation(Motion.pick(Motion.smooth)) { model.localPage = on }
    }

    // MARK: will it open?

    enum Reach: Equatable { case open, onlyThisMac, nothing }

    /// Many development servers answer only this Mac until they're told otherwise, and the link would fail with no reason given.
    static func reach(address: String, port: UInt16) -> Reach {
        if answers(address, port) { return .open }
        return answers("127.0.0.1", port) || answers("::1", port) ? .onlyThisMac : .nothing
    }

    static func port(of url: URL) -> UInt16 { url.port.flatMap(UInt16.init(exactly:)) ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }

    /// Opens a connection and closes it again, without sending anything.
    private static func answers(_ host: String, _ port: UInt16) -> Bool {
        var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
        hints.ai_flags = AI_NUMERICHOST; hints.ai_socktype = SOCK_STREAM
        guard getaddrinfo(host, String(port), &hints, &list) == 0, let info = list?.pointee else { return false }
        defer { freeaddrinfo(list) }
        let s = socket(info.ai_family, info.ai_socktype, info.ai_protocol)
        guard s >= 0 else { return false }
        defer { close(s) }
        _ = fcntl(s, F_SETFL, O_NONBLOCK)
        if connect(s, info.ai_addr, info.ai_addrlen) == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var wait = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
        guard poll(&wait, 1, 700) == 1 else { return false }
        var problem: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(s, SOL_SOCKET, SO_ERROR, &problem, &size) == 0 && problem == 0
    }

    // MARK: what to say

    /// Each line has to fit in the closed island.
    static func words(_ reach: Reach, url: URL) -> (title: String, detail: String) {
        switch reach {
        case .open: return ("Copied for your other devices", short(url))
        case .onlyThisMac: return ("Copied, but it won't open yet", "Your server only answers this Mac")
        case .nothing: return ("Copied, but nothing is running", "No answer on port \(port(of: url))")
        }
    }

    static func short(_ url: URL) -> String { url.absoluteString.replacingOccurrences(of: #"^https?://"#, with: "", options: .regularExpression) }

    // MARK: the shortcuts

    @MainActor private static var busy = false

    /// ⌃⌥L
    @MainActor static func copy() {
        withPage { raw in
            guard let address = address() else { return ("No network address", "Connect to Wi-Fi or Ethernet first") }
            guard let url = swap(raw, for: address) else { return ("That page isn't on this Mac", "This works on localhost pages") }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
            let found = await Task.detached { reach(address: address, port: port(of: url)) }.value
            return words(found, url: url)
        }
    }

    /// ⌃⌥O
    @MainActor static func open() { withPage { await DeviceLink.send($0, address: address()) } }

    /// Gets the page's address from the browser, does something with it, and says how that went.
    @MainActor private static func withPage(_ work: @escaping @MainActor (String) async -> (title: String, detail: String)) {
        guard !busy else { return }
        busy = true
        let id = currentBrowser()
        Task {
            defer { busy = false }
            guard let id else { return say("No browser is open", "Open your localhost page first") }
            switch await page(in: id) {
            case .refused: say("Veylit can't see that tab", "Allow it in Privacy › Automation")
            case .none: say("No page to share", "Open your localhost page first")
            case .address(let raw): let w = await work(raw); say(w.title, w.detail)
            }
        }
    }

    /// The answer shows in the closed island, so an open one closes first.
    @MainActor private static func say(_ title: String, _ detail: String) {
        IslandController.shared?.collapse()
        LiveCenter.shared.post(title: title, detail: detail, kind: "link", notify: false)
    }
}

// MARK: - Settings

struct LocalLinkSettings: View {
    private struct Browser: Identifiable, Equatable { let id: String, name: String; var access: LocalLink.Access }
    @AppStorage("linkButton") private var button = true
    @State private var open: [Browser] = []
    @State private var asking = false

    var body: some View {
        Section {
            Toggle("Show a link button on localhost pages", isOn: $button)
                .onChange(of: button) { _, on in if !on { LocalLink.show(false) } }
            if open.isEmpty {
                LabeledContent("Browser access") { Text("Open your browser first").foregroundStyle(.secondary) }
            }
            ForEach(open) { b in
                LabeledContent("Access to \(b.name)") {
                    switch b.access {
                    case .allowed: Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .refused: Button("Open Privacy Settings…") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!) }
                    case .notAsked, .closed: Button("Allow…") { ask(b.id) }.disabled(asking)
                    }
                }
            }
        } header: { Text("Localhost links") } footer: {
            Text("The button is in the island's top row. When it's on, Veylit reads your current tab's address each time the island opens. The address stays on this Mac. ⌃⌥L and ⌃⌥O need the same access.")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            while !Task.isCancelled { await refresh(); try? await Task.sleep(for: .seconds(2)) }
        }
    }

    private func refresh() async {
        let running = NSWorkspace.shared.runningApplications.compactMap { app in
            app.bundleIdentifier.flatMap { LocalLink.browsers.contains($0) ? (id: $0, name: app.localizedName ?? "your browser") : nil }
        }
        let found = await Task.detached { running.map { Browser(id: $0.id, name: $0.name, access: LocalLink.access($0.id)) } }.value
            .sorted { $0.name < $1.name }
        if found != open { open = found }
    }

    /// macOS asks once. The answer can take a while, so it's waited for away from the window.
    private func ask(_ id: String) {
        asking = true
        Task {
            _ = await Task.detached { LocalLink.access(id, ask: true) }.value
            asking = false
            await refresh()
        }
    }
}
