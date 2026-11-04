import Foundation

enum RouteMode: String, Codable, CaseIterable {
    case onlySelected   // selected apps use the VPN, everything else direct
    case allExceptSelected  // everything uses the VPN except selected apps

    var label: String {
        switch self {
        case .onlySelected: return "Only these apps"
        case .allExceptSelected: return "All apps except these"
        }
    }
}

enum TunnelError: LocalizedError {
    case singBoxMissing
    case invalidConfig(String)
    case adminFailed(String)
    case adminCancelled
    case unreachable

    var errorDescription: String? {
        switch self {
        case .singBoxMissing: return "sing-box not found. Run: brew install sing-box"
        case .invalidConfig(let msg): return "Config check failed: \(msg)"
        case .adminFailed(let msg): return msg
        case .adminCancelled: return "Cancelled."
        case .unreachable: return "The VPN server isn't responding."
        }
    }
}

/// Runs the tunnel through the root helper (Resources/helper). The helper is installed once
/// with an admin prompt; after that sudo lets this user run only that helper, without a password.
enum Tunnel {
    /// Per-user app data (settings).
    static let dir: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "SplitVPN")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return url
    }()

    static let probePort = 17891
    private static let ctl = "/usr/local/libexec/splitvpn/splitvpn-ctl"
    private static let pidPath = "/Library/Application Support/SplitVPN/sing-box.pid"
    /// Where versions before the helper kept their pid file.
    private static var legacyPid: URL { dir.appending(path: "sing-box.pid") }

    static var singBox: String? {
        ["/opt/homebrew/bin/sing-box", "/usr/local/bin/sing-box"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var helperReady: Bool {
        FileManager.default.isExecutableFile(atPath: ctl) && run("/usr/bin/sudo", ["-n", ctl, "ping"]).status == 0
    }

    /// One admin prompt: copies the helper and sing-box into root-owned locations and adds the sudo rule.
    static func installHelper() throws {
        guard let bin = singBox else { throw TunnelError.singBoxMissing }
        guard let script = Bundle.main.path(forResource: "install-helper", ofType: "sh", inDirectory: "helper") else {
            throw TunnelError.adminFailed("The helper files are missing from the app bundle. Rebuild with build.sh.")
        }
        try admin("/bin/sh \(q(script)) \(q(NSUserName())) \(q(bin)) \(q(legacyPid.path))")
        guard helperReady else { throw TunnelError.adminFailed("The helper didn't install correctly.") }
    }

    struct Params: Encodable {
        let private_key: String
        let public_key: String
        let server_ip: String
        let apps: [String]
        let mode: String
    }

    static func start(privateKey: String, server: Server, apps: [String], mode: RouteMode) throws {
        let params = Params(private_key: privateKey, public_key: server.publicKey, server_ip: server.ip,
                            apps: apps, mode: mode.rawValue)
        let input = try JSONEncoder().encode(params)
        let result = run("/usr/bin/sudo", ["-n", ctl, "start"], input: input)
        switch result.status {
        case 0: return
        case 3: throw TunnelError.unreachable
        case 4: throw TunnelError.invalidConfig(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        default: throw TunnelError.adminFailed(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// Stops a tunnel started before the helper existed. Uses an admin prompt, so call on the main thread.
    static func stopLegacyIfNeeded() throws {
        guard FileManager.default.fileExists(atPath: legacyPid.path) else { return }
        if !helperReady {
            // The installer also stops the old tunnel, so this is the only password prompt.
            try installHelper()
        } else {
            let pid = q(legacyPid.path)
            try admin("if [ -f \(pid) ]; then kill $(cat \(pid)) 2>/dev/null; rm -f \(pid); fi ; true")
        }
    }

    static func stop() throws {
        guard FileManager.default.isExecutableFile(atPath: ctl) else { return }
        let result = run("/usr/bin/sudo", ["-n", ctl, "stop"])
        if result.status != 0 { throw TunnelError.adminFailed(result.output) }
    }

    static var isRunning: Bool {
        run("/usr/bin/pgrep", ["-f", "sing-box run -c"]).status == 0
    }

    /// When the running tunnel was started (the pid file is written at launch).
    static var startedAt: Date? {
        for path in [pidPath, legacyPid.path] {
            if let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date {
                return date
            }
        }
        return nil
    }

    /// Tunnels started by older versions have no probe port, so a failed probe means nothing.
    static var hasProbe: Bool {
        FileManager.default.fileExists(atPath: pidPath)
    }

    // MARK: helpers

    private static func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func admin(_ shell: String) throws {
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with prompt \"SplitVPN needs to set up its network helper. You'll only be asked once.\" with administrator privileges"
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        if let err {
            if (err[NSAppleScript.errorNumber] as? Int) == -128 { throw TunnelError.adminCancelled }
            throw TunnelError.adminFailed(err[NSAppleScript.errorMessage] as? String ?? "Admin authorization failed.")
        }
    }

    @discardableResult
    private static func run(_ path: String, _ args: [String], input: Data? = nil) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        let inPipe = Pipe()
        p.standardInput = input == nil ? FileHandle.nullDevice : inPipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        if let input {
            inPipe.fileHandleForWriting.write(input)
            try? inPipe.fileHandleForWriting.close()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
