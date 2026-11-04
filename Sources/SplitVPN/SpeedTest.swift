import Foundation

/// Measures speed through the tunnel's local probe port against Cloudflare's speed test servers.
enum SpeedTest {
    private static let base = "https://speed.cloudflare.com"
    /// Cloudflare rejects single downloads above roughly 25 MB, so streams re-request in a loop.
    private static let chunk = 25_000_000
    private static let streams = 4
    private static let duration: TimeInterval = 8
    private static let warmup: TimeInterval = 1

    static func configuration(port: Int) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = streams
        config.connectionProxyDictionary = [
            kCFNetworkProxiesSOCKSEnable as String: 1,
            kCFNetworkProxiesSOCKSProxy as String: "127.0.0.1",
            kCFNetworkProxiesSOCKSPort as String: port,
        ]
        return config
    }

    /// Lowest of several round trips, after one to open the connection.
    static func ping(port: Int) async -> Int? {
        let session = URLSession(configuration: configuration(port: port))
        defer { session.invalidateAndCancel() }
        let url = URL(string: "\(base)/__down?bytes=0")!
        var best: TimeInterval?
        for i in 0..<6 {
            let start = Date()
            guard (try? await session.data(from: url)) != nil else { return nil }
            let elapsed = Date().timeIntervalSince(start)
            if i > 0 { best = min(best ?? elapsed, elapsed) }
        }
        return best.map { Int(($0 * 1000).rounded()) }
    }

    /// Runs parallel streams for a fixed time and returns Mbps, reporting live values along the way.
    static func measure(port: Int, upload: Bool, progress: @escaping @MainActor (Double) -> Void) async -> Double? {
        let counter = Counter(upload: upload)
        let session = URLSession(configuration: configuration(port: port), delegate: counter, delegateQueue: nil)
        counter.session = session
        defer { session.invalidateAndCancel() }
        for _ in 0..<streams { counter.startTask() }

        let start = Date()
        var baseline: (time: TimeInterval, bytes: Int64)?
        var mbps: Double?
        while true {
            try? await Task.sleep(for: .milliseconds(250))
            let elapsed = Date().timeIntervalSince(start)
            if Task.isCancelled || counter.failed { break }
            if elapsed < warmup { continue }
            let bytes = counter.total
            guard let b = baseline else { baseline = (elapsed, bytes); continue }
            if elapsed > b.time {
                let value = Double(bytes - b.bytes) * 8 / (elapsed - b.time) / 1_000_000
                mbps = value
                await progress(value)
            }
            if elapsed >= duration { break }
        }
        counter.stop()
        return mbps
    }

    private final class Counter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let upload: Bool
        weak var session: URLSession?
        private let lock = NSLock()
        private var bytes: Int64 = 0
        private var stopped = false
        private var errors = 0
        private let body: Data

        init(upload: Bool) {
            self.upload = upload
            body = upload ? Data(count: SpeedTest.chunk) : Data()
        }

        var total: Int64 { lock.withLock { bytes } }
        /// Every stream has errored at least once with nothing transferred.
        var failed: Bool { lock.withLock { errors >= SpeedTest.streams && bytes == 0 } }

        func stop() { lock.withLock { stopped = true } }

        func startTask() {
            guard let session, !lock.withLock({ stopped }) else { return }
            if upload {
                var request = URLRequest(url: URL(string: "\(SpeedTest.base)/__up")!)
                request.httpMethod = "POST"
                session.uploadTask(with: request, from: body).resume()
            } else {
                session.dataTask(with: URL(string: "\(SpeedTest.base)/__down?bytes=\(SpeedTest.chunk)")!).resume()
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            if !upload { lock.withLock { bytes += Int64(data.count) } }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            if upload { lock.withLock { bytes += bytesSent } }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            // Keep the stream busy until time is up, but don't hammer a dead connection.
            if error != nil { lock.withLock { errors += 1 } } else { startTask() }
        }
    }
}
