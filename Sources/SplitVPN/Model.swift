import AppKit
import Foundation
import Network

struct AppEntry: Codable, Hashable {
    var path: String
    var enabled: Bool
}

struct Settings: Codable {
    var countryId: Int?
    var server: Server?
    var apps: [AppEntry] = []
    var mode: RouteMode = .onlySelected
    var recentCountries: [Int] = []

    init() {}

    // Older versions stored apps as plain paths and the key in this file.
    private enum Keys: String, CodingKey { case countryId, server, apps, mode, recentCountries, privateKey }
    var legacyKey: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        countryId = try c.decodeIfPresent(Int.self, forKey: .countryId)
        server = try c.decodeIfPresent(Server.self, forKey: .server)
        mode = (try? c.decodeIfPresent(RouteMode.self, forKey: .mode)) ?? .onlySelected
        recentCountries = (try? c.decodeIfPresent([Int].self, forKey: .recentCountries)) ?? []
        legacyKey = try? c.decodeIfPresent(String.self, forKey: .privateKey)
        if let entries = try? c.decodeIfPresent([AppEntry].self, forKey: .apps) {
            apps = entries
        } else if let paths = try? c.decodeIfPresent([String].self, forKey: .apps) {
            apps = paths.map { AppEntry(path: $0, enabled: true) }
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encodeIfPresent(countryId, forKey: .countryId)
        try c.encodeIfPresent(server, forKey: .server)
        try c.encode(apps, forKey: .apps)
        try c.encode(mode, forKey: .mode)
        try c.encode(recentCountries, forKey: .recentCountries)
    }
}

enum Phase: Equatable {
    case off, connecting, connected
    case failed(Failure)
}

enum Failure: Equatable {
    case badToken
    case unreachable(country: String?)
    case singBoxMissing
    case other(String)
}

enum Action: Hashable {
    case cancel, pasteToken, retry, useFastest, useNormalConnection
}

struct Status {
    var title: String
    var detail: String
    var isError = false
    var actions: [Action] = []
}

enum TokenCheck: Equatable { case idle, checking, valid(String), invalid }

enum OpenMenu { case country, addApp }

enum SpeedStage: Equatable { case idle, ping, download, upload, done, failed }

struct SpeedResult: Equatable {
    var stage: SpeedStage = .idle
    var ping: Int?
    var download: Double?
    var upload: Double?
}

@MainActor
final class Model: ObservableObject {
    @Published var settings: Settings { didSet { if !isPreview { save() } } }
    private var isPreview = false
    @Published private(set) var privateKey: String?
    @Published var showOnboarding = false

    @Published var phase: Phase = .off
    @Published var vpnIP: String?
    @Published var dropped = false
    @Published var offline = false
    @Published var notice: (title: String, detail: String)?
    @Published var now = Date()

    @Published var speed = SpeedResult()
    private var speedTask: Task<Void, Never>?
    /// Identifies the current run so a cancelled one can't write results back.
    private var speedRun: UUID?

    @Published var countries: [Country] = []
    @Published var latency: [Int: Int] = [:]
    @Published var running: Set<String> = []

    @Published var appSearch = ""
    @Published var countrySearch = ""
    @Published var openMenu: OpenMenu?

    @Published var token = "" { didSet { if token != oldValue { scheduleTokenCheck() } } }
    @Published var tokenCheck: TokenCheck = .idle

    private static let settingsURL = Tunnel.dir.appending(path: "settings.json")
    private var timer: Timer?
    private var probeTick = 0
    private var cancelRequested = false
    private var pendingLatency: Set<Int> = []
    private var serverCache: [Int: Server] = [:]
    private var tokenTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    /// Routing changed while a connect was in flight; restart once it's up.
    private var routingChangedWhileConnecting = false
    private let pathMonitor = NWPathMonitor()

    /// Preview instance for snapshots: no keychain, files, timers or network.
    init(preview settings: Settings, key: String?) {
        isPreview = true
        self.settings = settings
        self.privateKey = key
        showOnboarding = key == nil
    }

    init() {
        var loaded = Settings()
        if let data = try? Data(contentsOf: Self.settingsURL),
           let s = try? JSONDecoder().decode(Settings.self, from: data) {
            loaded = s
        }
        if let legacy = loaded.legacyKey {
            Keychain.save(legacy)
            loaded.legacyKey = nil
        }
        settings = loaded
        privateKey = Keychain.read()
        showOnboarding = privateKey == nil
        save()

        pruneMissingApps()
        if Tunnel.isRunning { phase = .connected; Task { await probe() } }
        refresh()

        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in self?.offline = path.status != .satisfied }
        }
        pathMonitor.start(queue: .main)
        Task { countries = (try? await NordAPI.countries()) ?? [] }
    }

    // MARK: Status

    var switchState: SwitchState {
        switch phase {
        case .connecting: return .busy
        case .connected: return .on
        default: return .off
        }
    }

    var status: Status {
        switch phase {
        case .off:
            return Status(title: "Off", detail: "No apps on the VPN")
        case .connecting:
            let detail = settings.countryId == nil ? "Finding the fastest server" : "Connecting to \(countryName ?? "server")"
            return Status(title: "Connecting", detail: detail, actions: [.cancel])
        case .connected:
            if offline {
                return Status(title: "You're offline", detail: "Reconnects when you're back online.")
            }
            if dropped {
                return Status(title: "The VPN dropped, reconnecting", detail: "Chosen apps are paused so nothing leaks.",
                              actions: [.useNormalConnection])
            }
            let place = settings.server?.country ?? countryName ?? "Nord"
            return Status(title: "Connected", detail: "\(place) · \(uptime)")
        case .failed(let f):
            switch f {
            case .badToken:
                return Status(title: "Not connected", detail: "Nord didn't accept your token", isError: true,
                              actions: [.pasteToken, .retry])
            case .unreachable(let country):
                let title = country.map { "Couldn't reach a server in \($0)" } ?? "Couldn't reach a Nord server"
                return Status(title: title, detail: "Servers there aren't responding.", isError: true,
                              actions: country == nil ? [.retry] : [.useFastest, .retry])
            case .singBoxMissing:
                return Status(title: "Not connected", detail: "sing-box isn't installed. Run brew install sing-box.",
                              isError: true, actions: [.retry])
            case .other(let msg):
                return Status(title: "Not connected", detail: msg, isError: true, actions: [.retry])
            }
        }
    }

    var countryName: String? {
        guard let id = settings.countryId else { return nil }
        return countries.first { $0.id == id }?.name ?? settings.server?.country
    }

    private var uptime: String {
        guard let start = Tunnel.startedAt else { return "just now" }
        let mins = Int(now.timeIntervalSince(start) / 60)
        if mins < 1 { return "just now" }
        if mins < 60 { return "\(mins) min" }
        return "\(mins / 60) h \(mins % 60) min"
    }

    // MARK: Actions

    func perform(_ action: Action) {
        switch action {
        case .cancel: cancelConnect()
        case .pasteToken: beginTokenChange()
        case .retry: Task { await connect() }
        case .useFastest: chooseCountry(nil)
        case .useNormalConnection: Task { await disconnect() }
        }
    }

    func toggle() {
        switch phase {
        case .connecting: cancelConnect()
        case .connected: Task { await disconnect() }
        default: Task { await connect() }
        }
    }

    func connect() async {
        guard let key = privateKey else { showOnboarding = true; return }
        cancelSpeedTest()
        cancelRequested = false
        phase = .connecting
        dropped = false
        do {
            let server: Server
            if let fresh = try? await NordAPI.recommended(countryId: settings.countryId) {
                server = fresh
            } else if let cached = settings.server {
                server = cached
            } else {
                throw NordError.noServer
            }
            if cancelRequested { phase = Tunnel.isRunning ? .connected : .off; return }
            settings.server = server
            if !Tunnel.helperReady { try Tunnel.installHelper() }
            if cancelRequested { phase = Tunnel.isRunning ? .connected : .off; return }
            routingChangedWhileConnecting = false
            let apps = settings.apps.filter(\.enabled).map(\.path)
            let mode = settings.mode
            // The helper waits until traffic flows (up to ~40 s), so keep it off the main thread.
            try await Task.detached {
                try Tunnel.start(privateKey: key, server: server, apps: apps, mode: mode)
            }.value
            if cancelRequested {
                try? await Task.detached { try Tunnel.stop() }.value
                phase = .off
                return
            }
            phase = .connected
            now = Date()
            if routingChangedWhileConnecting {
                routingChangedWhileConnecting = false
                reconnectSoon()
            }
            await probe()
        } catch where cancelRequested {
            phase = Tunnel.isRunning ? .connected : .off
        } catch TunnelError.adminCancelled {
            phase = Tunnel.isRunning ? .connected : .off
        } catch TunnelError.unreachable {
            phase = .failed(.unreachable(country: countryName))
        } catch TunnelError.singBoxMissing {
            phase = .failed(.singBoxMissing)
        } catch NordError.badToken {
            phase = .failed(.badToken)
        } catch NordError.noServer {
            phase = .failed(.unreachable(country: countryName))
        } catch {
            phase = .failed(.other(error.localizedDescription))
        }
    }

    func disconnect() async {
        cancelSpeedTest()
        reconnectTask?.cancel()
        reconnectTask = nil
        do {
            // A tunnel from an older version needs the one-time helper install (admin prompt, main thread).
            try Tunnel.stopLegacyIfNeeded()
            try await Task.detached { try Tunnel.stop() }.value
            phase = .off
            vpnIP = nil
            dropped = false
        } catch TunnelError.adminCancelled {
        } catch {
            phase = .failed(.other(error.localizedDescription))
        }
    }

    private func cancelConnect() {
        cancelRequested = true
    }

    /// Apply routing changes. Batches quick successive edits into one restart.
    private func reconnectSoon() {
        if phase == .connecting { routingChangedWhileConnecting = true; return }
        guard phase == .connected else { return }
        reconnectTask?.cancel()
        reconnectTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, phase == .connected else { return }
            await connect()
        }
    }

    func setMode(_ mode: RouteMode) {
        guard mode != settings.mode else { return }
        settings.mode = mode
        reconnectSoon()
    }

    func chooseCountry(_ id: Int?) {
        openMenu = nil
        countrySearch = ""
        // A connect in progress already looked up its server; changing country now would be ignored.
        guard phase != .connecting, id != settings.countryId else { return }
        settings.countryId = id
        settings.server = nil
        if let id {
            settings.recentCountries.removeAll { $0 == id }
            settings.recentCountries.insert(id, at: 0)
            settings.recentCountries = Array(settings.recentCountries.prefix(3))
        }
        if phase == .connected { Task { await connect() } }
        else if case .failed = phase { phase = .off }
    }

    // MARK: Speed test

    var speedTesting: Bool { [.ping, .download, .upload].contains(speed.stage) }

    func runSpeedTest() {
        guard phase == .connected, !dropped, !speedTesting else { return }
        let run = UUID()
        speedRun = run
        speed = SpeedResult(stage: .ping)
        speedTask = Task {
            let port = Tunnel.probePort
            let current = { self.speedRun == run }
            let ping = await SpeedTest.ping(port: port)
            guard current() else { return }
            guard let ping else { speed.stage = .failed; return }
            speed.ping = ping
            speed.stage = .download
            let down = await SpeedTest.measure(port: port, upload: false) { if current() { self.speed.download = $0 } }
            guard current() else { return }
            speed.download = down
            speed.stage = .upload
            let up = await SpeedTest.measure(port: port, upload: true) { if current() { self.speed.upload = $0 } }
            guard current() else { return }
            speed.upload = up
            speed.stage = down == nil && up == nil ? .failed : .done
        }
    }

    private func cancelSpeedTest() {
        speedRun = nil
        speedTask?.cancel()
        speedTask = nil
        speed = SpeedResult()
    }

    // MARK: Apps

    var onVPNLabel: String {
        let n = settings.apps.filter(\.enabled).count
        return settings.mode == .onlySelected ? "\(n) on VPN" : "\(n) skip VPN"
    }

    var visibleApps: [AppEntry] {
        let q = appSearch.trimmingCharacters(in: .whitespaces).lowercased()
        let list = settings.apps.sorted { appName($0.path).lowercased() < appName($1.path).lowercased() }
        return q.isEmpty ? list : list.filter { appName($0.path).lowercased().contains(q) }
    }

    func toggleApp(_ path: String) {
        guard let i = settings.apps.firstIndex(where: { $0.path == path }) else { return }
        settings.apps[i].enabled.toggle()
        reconnectSoon()
    }

    func removeApp(_ path: String) {
        settings.apps.removeAll { $0.path == path }
        reconnectSoon()
    }

    func add(path: String) {
        openMenu = nil
        guard !settings.apps.contains(where: { $0.path == path }) else { return }
        settings.apps.append(AppEntry(path: path, enabled: true))
        reconnectSoon()
    }

    func chooseAppFile() {
        openMenu = nil
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !settings.apps.contains(where: { $0.path == url.path }) {
            settings.apps.append(AppEntry(path: url.path, enabled: true))
        }
        reconnectSoon()
    }

    /// Running apps with a Dock presence. Background services and agents are excluded.
    func runningApps() -> [String] {
        let own = Bundle.main.bundlePath
        let paths = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { $0.bundleURL?.path }
            .filter { $0 != own && !$0.hasPrefix("/System/Library/") }
        return Array(Set(paths)).sorted { appName($0).lowercased() < appName($1).lowercased() }
    }

    func isInList(_ path: String) -> Bool { settings.apps.contains { $0.path == path } }

    func appName(_ path: String) -> String {
        FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
    }

    /// Folder shown under apps that don't live in /Applications.
    func appLocation(_ path: String) -> String? {
        let folder = (path as NSString).deletingLastPathComponent
        if folder == "/Applications" || folder == "/System/Applications" { return nil }
        return (folder as NSString).abbreviatingWithTildeInPath
    }

    func icon(_ path: String) -> NSImage { NSWorkspace.shared.icon(forFile: path) }

    private func pruneMissingApps() {
        let missing = settings.apps.filter { !FileManager.default.fileExists(atPath: $0.path) }
        guard let first = missing.first else { return }
        settings.apps.removeAll { m in missing.contains(m) }
        showNotice(title: "\(appName(first.path)) isn't installed anymore", detail: "Removed from your list.")
    }

    private func showNotice(title: String, detail: String) {
        notice = (title, detail)
        Task {
            try? await Task.sleep(for: .seconds(8))
            notice = nil
        }
    }

    // MARK: Countries

    var filteredCountries: [Country] {
        let q = countrySearch.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? countries : countries.filter { $0.name.lowercased().contains(q) }
    }

    var recentCountries: [Country] {
        guard countrySearch.isEmpty else { return [] }
        return settings.recentCountries.compactMap { id in countries.first { $0.id == id } }
    }

    func loadLatency(_ id: Int) {
        guard latency[id] == nil, !pendingLatency.contains(id) else { return }
        pendingLatency.insert(id)
        Task {
            defer { pendingLatency.remove(id) }
            let server: Server
            if let cached = serverCache[id] {
                server = cached
            } else {
                guard let s = try? await NordAPI.recommended(countryId: id) else { return }
                serverCache[id] = s
                server = s
            }
            if let ms = await NordAPI.ping(server.ip) { latency[id] = ms }
        }
    }

    // MARK: Token

    func beginTokenChange() {
        token = ""
        tokenCheck = .idle
        showOnboarding = true
    }

    func cancelTokenChange() {
        token = ""
        tokenCheck = .idle
        showOnboarding = privateKey == nil
    }

    private func scheduleTokenCheck() {
        tokenTask?.cancel()
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count >= 16 else { tokenCheck = .idle; return }
        tokenCheck = .checking
        tokenTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            do {
                let key = try await NordAPI.privateKey(token: value)
                guard !Task.isCancelled else { return }
                tokenCheck = .valid(key)
            } catch {
                guard !Task.isCancelled else { return }
                tokenCheck = .invalid
            }
        }
    }

    func finishOnboarding() {
        guard case .valid(let key) = tokenCheck else { return }
        Keychain.save(key)
        privateKey = key
        token = ""
        tokenCheck = .idle
        showOnboarding = false
        if case .failed(.badToken) = phase { phase = .off }
    }

    var maskedToken: String {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > 8 else { return String(repeating: "•", count: t.count) }
        return String(t.prefix(4)) + String(repeating: "•", count: min(t.count - 8, 24)) + String(t.suffix(4))
    }

    // MARK: Refresh

    private func tick() {
        refresh()
        probeTick += 1
        if phase == .connected, !offline, probeTick % 7 == 0 { Task { await probe() } }
    }

    private func refresh() {
        now = Date()
        running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
        let alive = Tunnel.isRunning
        if phase == .connected && !alive { phase = .off; vpnIP = nil; cancelSpeedTest() }
        if phase == .off && alive { phase = .connected; Task { await probe() } }
    }

    /// Checks the tunnel through its local probe port and reads the VPN IP.
    private func probe() async {
        if let info = try? await NordAPI.insightsThroughTunnel(port: Tunnel.probePort) {
            vpnIP = info.ip
            dropped = false
        } else if phase == .connected, Tunnel.hasProbe {
            dropped = true
            cancelSpeedTest()
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        try? data.write(to: Self.settingsURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.settingsURL.path)
    }
}
