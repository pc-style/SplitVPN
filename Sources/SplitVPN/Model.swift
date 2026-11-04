import AppKit
import Foundation

struct Settings: Codable {
    var privateKey: String?
    var countryId: Int?
    var server: Server?
    var apps: [String] = []
    var mode: RouteMode = .onlySelected
}

@MainActor
final class Model: ObservableObject {
    @Published var settings: Settings { didSet { save() } }
    @Published var countries: [Country] = []
    @Published var connected = false
    @Published var busy = false
    @Published var error: String?
    @Published var log = ""
    @Published var token = ""  // only held in memory until exchanged for the key

    private static let settingsURL = Tunnel.dir.appending(path: "settings.json")
    private var timer: Timer?

    init() {
        if let data = try? Data(contentsOf: Self.settingsURL),
           let s = try? JSONDecoder().decode(Settings.self, from: data) {
            settings = s
        } else {
            settings = Settings()
        }
        connected = Tunnel.isRunning
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshStatus() }
        }
        Task { await loadCountries() }
    }

    var hasKey: Bool { settings.privateKey != nil }

    func refreshStatus() {
        connected = Tunnel.isRunning
        log = Tunnel.logTail()
    }

    func loadCountries() async {
        countries = (try? await NordAPI.countries()) ?? []
    }

    func saveToken(_ token: String) async {
        await perform {
            let key = try await NordAPI.privateKey(token: token.trimmingCharacters(in: .whitespacesAndNewlines))
            self.settings.privateKey = key
        }
    }

    func forgetKey() {
        settings.privateKey = nil
    }

    func pickServer() async {
        await perform {
            self.settings.server = try await NordAPI.recommended(countryId: self.settings.countryId)
        }
        if connected { await reconnect() }
    }

    func addApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        add(paths: panel.urls.map(\.path))
    }

    /// Running apps with a Dock presence. Background services and agents are excluded.
    func runningApps() -> [String] {
        let own = Bundle.main.bundlePath
        let paths = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { $0.bundleURL?.path }
            .filter { $0 != own && !settings.apps.contains($0) }
        return Array(Set(paths)).sorted { appName($0).lowercased() < appName($1).lowercased() }
    }

    func add(paths: [String]) {
        let new = paths.filter { !settings.apps.contains($0) }
        guard !new.isEmpty else { return }
        settings.apps.append(contentsOf: new)
        settings.apps.sort { appName($0).lowercased() < appName($1).lowercased() }
        if connected { Task { await reconnect() } }
    }

    func removeApp(_ path: String) {
        settings.apps.removeAll { $0 == path }
        if connected { Task { await reconnect() } }
    }

    func setMode(_ mode: RouteMode) {
        settings.mode = mode
        if connected { Task { await reconnect() } }
    }

    func toggle() async {
        if connected { await disconnect() } else { await connect() }
    }

    func connect() async {
        await perform {
            guard let key = self.settings.privateKey else { return }
            if self.settings.server == nil {
                self.settings.server = try await NordAPI.recommended(countryId: self.settings.countryId)
            }
            guard let server = self.settings.server else { return }
            try Tunnel.write(config: Tunnel.config(privateKey: key, server: server,
                                                   apps: self.settings.apps, mode: self.settings.mode))
            try Tunnel.check()
            try Tunnel.start()
            try await Task.sleep(for: .seconds(1.5))
        }
        refreshStatus()
        if !connected && error == nil { error = "sing-box exited. See log below." }
    }

    func disconnect() async {
        await perform { try Tunnel.stop() }
        refreshStatus()
    }

    /// Restart with the new config. start() kills the old instance, so this is one admin prompt.
    func reconnect() async {
        await connect()
    }

    func appName(_ path: String) -> String {
        FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
    }

    func icon(_ path: String) -> NSImage {
        NSWorkspace.shared.icon(forFile: path)
    }

    func menuIcon(_ path: String) -> NSImage {
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    private func perform(_ work: @escaping () async throws -> Void) async {
        busy = true
        error = nil
        defer { busy = false }
        do { try await work() } catch { self.error = error.localizedDescription }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        try? data.write(to: Self.settingsURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.settingsURL.path)
    }
}
