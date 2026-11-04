import Foundation

struct Country: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
    let code: String
}

struct Server: Codable, Hashable {
    let hostname: String
    let ip: String
    let publicKey: String
    let country: String
    let load: Int
}

enum NordError: LocalizedError {
    case badToken
    case noServer
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .badToken: return "Nord rejected the token. Generate a new one in the Nord dashboard."
        case .noServer: return "No WireGuard server found for that country."
        case .http(let code): return "Nord API returned HTTP \(code)."
        }
    }
}

enum NordAPI {
    static let base = URL(string: "https://api.nordvpn.com/v1")!

    static func privateKey(token: String) async throws -> String {
        var req = URLRequest(url: base.appending(path: "users/services/credentials"))
        let auth = Data("token:\(token)".utf8).base64EncodedString()
        req.setValue("Basic \(auth)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw NordError.badToken }
        guard code == 200 else { throw NordError.http(code) }
        struct Creds: Decodable { let nordlynx_private_key: String }
        return try JSONDecoder().decode(Creds.self, from: data).nordlynx_private_key
    }

    static func countries() async throws -> [Country] {
        let (data, _) = try await URLSession.shared.data(from: base.appending(path: "servers/countries"))
        return try JSONDecoder().decode([Country].self, from: data).sorted { $0.name < $1.name }
    }

    static func recommended(countryId: Int?) async throws -> Server {
        var comps = URLComponents(url: base.appending(path: "servers/recommendations"), resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "filters[servers_technologies][identifier]", value: "wireguard_udp"),
            URLQueryItem(name: "limit", value: "1"),
        ]
        if let countryId { items.append(URLQueryItem(name: "filters[country_id]", value: String(countryId))) }
        comps.queryItems = items
        let (data, resp) = try await URLSession.shared.data(from: comps.url!)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw NordError.http(code) }

        struct Meta: Decodable { let name: String; let value: String }
        struct Tech: Decodable { let identifier: String; let metadata: [Meta]? }
        struct CountryRef: Decodable { let name: String }
        struct Location: Decodable { let country: CountryRef }
        struct Raw: Decodable {
            let hostname: String
            let station: String
            let load: Int
            let technologies: [Tech]
            let locations: [Location]
        }
        guard let raw = try JSONDecoder().decode([Raw].self, from: data).first,
              let key = raw.technologies.first(where: { $0.identifier == "wireguard_udp" })?
                .metadata?.first(where: { $0.name == "public_key" })?.value
        else { throw NordError.noServer }
        return Server(hostname: raw.hostname, ip: raw.station, publicKey: key,
                      country: raw.locations.first?.country.name ?? "", load: raw.load)
    }
}

extension NordAPI {
    struct Insights: Decodable {
        let ip: String
        let country: String?
        let protected: Bool?
    }

    /// Asks Nord what IP a request arrives from, sent through the tunnel's local SOCKS probe port.
    static func insightsThroughTunnel(port: Int) async throws -> Insights {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.connectionProxyDictionary = [
            kCFNetworkProxiesSOCKSEnable as String: 1,
            kCFNetworkProxiesSOCKSProxy as String: "127.0.0.1",
            kCFNetworkProxiesSOCKSPort as String: port,
        ]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, _) = try await session.data(from: base.appending(path: "helpers/ips/insights"))
        return try JSONDecoder().decode(Insights.self, from: data)
    }

    /// Round trip to a server in ms, using the system ping.
    static func ping(_ ip: String) async -> Int? {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/sbin/ping")
                p.arguments = ["-c", "1", "-t", "2", ip]
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { return cont.resume(returning: nil) }
                let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                p.waitUntilExit()
                guard let r = out.range(of: #"time=([\d.]+)"#, options: .regularExpression) else {
                    return cont.resume(returning: nil)
                }
                let ms = Double(out[r].dropFirst(5)).map { Int($0.rounded()) }
                cont.resume(returning: ms)
            }
        }
    }
}
