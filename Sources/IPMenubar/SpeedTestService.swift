import Foundation
import Security

struct SpeedResult: Equatable {
    var downloadBps: Double
    var uploadBps: Double
    var idleLatencyMs: Double?
    var serverLabel: String?
    var testedAt: Date = Date()
}

enum SpeedTestService {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 12
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) ip-menubar/1.0",
            "Accept": "*/*",
            "Cache-Control": "no-cache",
        ]
        return URLSession(configuration: config)
    }()

    static func run() async -> SpeedResult? {
        guard let server = await OoklaDirectory.shared.currentServer() else {
            return nil
        }
        let ping = await OoklaHTTP.latency(to: server, session: session, samples: 5)
        let download = await measureDownload(server: server)
        let upload = await measureUpload(server: server)
        guard let download, let upload, download > 0, upload > 0 else {
            return nil
        }
        return SpeedResult(
            downloadBps: download,
            uploadBps: upload,
            idleLatencyMs: ping,
            serverLabel: server.label
        )
    }

    private static func measureDownload(server: OoklaServer) async -> Double? {
        let urls = downloadURLs(for: server)
        guard !urls.isEmpty else { return nil }
        return await measure(seconds: 10, workers: 4) { session in
            guard let url = urls.randomElement() else { return 0 }
            do {
                let (data, response) = try await session.data(from: url)
                guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
                    return 0
                }
                return data.count
            } catch {
                return 0
            }
        }
    }

    private static func measureUpload(server: OoklaServer) async -> Double? {
        let urls = uploadURLs(for: server)
        guard !urls.isEmpty else { return nil }
        let payload = randomPayload(bytes: 512 * 1024)
        return await measure(seconds: 10, workers: 4) { session in
            guard let url = urls.randomElement() else { return 0 }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 12
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.httpBody = payload
            do {
                let (_, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, (200 ..< 500).contains(http.statusCode) else {
                    return 0
                }
                return payload.count
            } catch {
                return 0
            }
        }
    }

    private static func measure(seconds: TimeInterval, workers: Int, work: @escaping @Sendable (URLSession) async -> Int) async -> Double? {
        let counter = ByteCounter()
        let deadline = Date().addingTimeInterval(seconds)
        let started = Date()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< workers {
                group.addTask {
                    while Date() < deadline {
                        let bytes = await work(Self.session)
                        if bytes > 0 {
                            await counter.add(bytes)
                        } else {
                            try? await Task.sleep(for: .milliseconds(200))
                        }
                    }
                }
            }
        }
        let elapsed = Date().timeIntervalSince(started)
        let total = await counter.total
        guard elapsed > 0, total > 0 else { return nil }
        return Double(total) * 8 / elapsed
    }

    private static func downloadURLs(for server: OoklaServer) -> [URL] {
        let size = URLQueryItem(name: "size", value: "15000000")
        return [
            server.url(path: "/download", query: [size]),
            server.url(path: "/speedtest/random3500x3500.jpg"),
        ].compactMap { $0 }
    }

    private static func uploadURLs(for server: OoklaServer) -> [URL] {
        [
            server.url(path: "/upload"),
            server.url(path: "/speedtest/upload.php"),
        ].compactMap { $0 }
    }

    private static func randomPayload(bytes: Int) -> Data {
        var buffer = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, buffer.count, &buffer)
        return Data(buffer)
    }
}

private actor ByteCounter {
    private(set) var total = 0
    func add(_ bytes: Int) {
        total += bytes
    }
}

enum SpeedFormat {
    static func compactMbps(_ bitsPerSecond: Double) -> String {
        let mbps = bitsPerSecond / 1_000_000
        if mbps >= 10 {
            return String(format: "%.0fM", mbps)
        }
        if mbps >= 1 {
            return String(format: "%.1fM", mbps)
        }
        let kbps = bitsPerSecond / 1_000
        return String(format: "%.0fK", kbps)
    }

    static func menuMbps(_ bitsPerSecond: Double) -> String {
        let mbps = bitsPerSecond / 1_000_000
        if mbps >= 10 {
            return String(format: "%.0f Mbps", mbps)
        }
        if mbps >= 1 {
            return String(format: "%.1f Mbps", mbps)
        }
        return String(format: "%.0f Kbps", bitsPerSecond / 1_000)
    }

    static func compact(_ result: SpeedResult) -> String {
        "↓\(compactMbps(result.downloadBps)) ↑\(compactMbps(result.uploadBps))"
    }
}
