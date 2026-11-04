import Foundation

enum RouteMode: String, Codable, CaseIterable {
    case onlySelected   // selected apps use the VPN, everything else direct
    case allExceptSelected  // everything uses the VPN except selected apps

    var label: String {
        switch self {
        case .onlySelected: return "Only selected apps use VPN"
        case .allExceptSelected: return "All apps except selected use VPN"
        }
    }
}

enum TunnelError: LocalizedError {
    case singBoxMissing
    case invalidConfig(String)
    case adminFailed(String)

    var errorDescription: String? {
        switch self {
        case .singBoxMissing: return "sing-box not found. Run: brew install sing-box"
        case .invalidConfig(let msg): return "Config check failed: \(msg)"
        case .adminFailed(let msg): return msg
        }
    }
}

enum Tunnel {
    static let dir: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "SplitVPN")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return url
    }()
    static var configURL: URL { dir.appending(path: "config.json") }
    static var logURL: URL { dir.appending(path: "sing-box.log") }
    static var pidURL: URL { dir.appending(path: "sing-box.pid") }

    static var singBox: String? {
        ["/opt/homebrew/bin/sing-box", "/usr/local/bin/sing-box"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func config(privateKey: String, server: Server, apps: [String], mode: RouteMode) -> [String: Any] {
        // Match the whole bundle so helper processes (Chrome Helper, Electron renderers) are included.
        let patterns = apps.map { "^" + NSRegularExpression.escapedPattern(for: $0.hasSuffix("/") ? $0 : $0 + "/") }
        let (matched, other) = mode == .onlySelected ? ("nord", "direct") : ("direct", "nord")

        var rules: [[String: Any]] = [
            // Keep Tailscale and local networks off the VPN.
            ["ip_cidr": ["100.64.0.0/10", "fd7a:115c:a1e0::/48"], "outbound": "direct"],
            ["ip_is_private": true, "outbound": "direct"],
        ]
        if !patterns.isEmpty {
            rules.append(["process_path_regex": patterns, "outbound": matched])
        }

        return [
            "log": ["level": "info", "timestamp": true],
            "dns": ["servers": [["type": "local", "tag": "local"]]],
            "inbounds": [[
                "type": "tun", "tag": "tun-in",
                "address": ["172.19.0.1/30"],
                "mtu": 1420,
                "auto_route": true,
                "strict_route": false,
                "stack": "system",
            ]],
            "endpoints": [[
                "type": "wireguard", "tag": "nord",
                "mtu": 1420,
                "address": ["10.5.0.2/32"],
                "private_key": privateKey,
                "peers": [[
                    "address": server.ip,
                    "port": 51820,
                    "public_key": server.publicKey,
                    "allowed_ips": ["0.0.0.0/0", "::/0"],
                    "persistent_keepalive_interval": 25,
                ]],
            ]],
            "outbounds": [["type": "direct", "tag": "direct"]],
            "route": [
                "auto_detect_interface": true,
                "find_process": true,
                "default_domain_resolver": "local",
                "rules": rules,
                "final": other,
            ],
        ]
    }

    static func write(config: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: configURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
    }

    static func check() throws {
        guard let bin = singBox else { throw TunnelError.singBoxMissing }
        let (status, out) = run(bin, ["check", "-c", configURL.path])
        if status != 0 { throw TunnelError.invalidConfig(out.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    static func start() throws {
        guard let bin = singBox else { throw TunnelError.singBoxMissing }
        // Kill any previous instance first so reconnecting needs only one admin prompt.
        let cmd = "\(killCmd) ; sleep 0.5 ; \(q(bin)) run -c \(q(configURL.path)) > \(q(logURL.path)) 2>&1 < /dev/null & echo $! > \(q(pidURL.path))"
        try admin(cmd)
    }

    static func stop() throws {
        try admin(killCmd)
    }

    /// Kill via the pid file. pkill -f would also match the admin shell running this command.
    private static var killCmd: String {
        "if [ -f \(q(pidURL.path)) ]; then kill $(cat \(q(pidURL.path))) 2>/dev/null; rm -f \(q(pidURL.path)); fi ; true"
    }

    static var isRunning: Bool {
        let (status, _) = run("/usr/bin/pgrep", ["-f", "sing-box run -c " + configURL.path])
        return status == 0
    }

    static func logTail(_ lines: Int = 6) -> String {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return "" }
        return text.split(separator: "\n").suffix(lines).joined(separator: "\n")
    }

    // MARK: helpers

    private static func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func admin(_ shell: String) throws {
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with prompt \"SplitVPN needs to change network routes.\" with administrator privileges"
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        if let err {
            let msg = err[NSAppleScript.errorMessage] as? String ?? "Admin authorization failed."
            throw TunnelError.adminFailed(msg)
        }
    }

    @discardableResult
    private static func run(_ path: String, _ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
