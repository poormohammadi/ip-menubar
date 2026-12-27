import Foundation

struct OoklaServer: Equatable {
    var id: String
    var hostname: String
    var port: UInt16
    var name: String
    var country: String
    var sponsor: String

    var label: String {
        if sponsor.isEmpty {
            return "\(name), \(country)"
        }
        return "\(name), \(country) · \(sponsor)"
    }

    var shortLabel: String {
        "\(name), \(country)"
    }

    func url(path: String, query: [URLQueryItem] = []) -> URL? {
        var components = URLComponents()
        components.scheme = "http"
        components.host = hostname
        components.port = Int(port)
        components.path = path
        if !query.isEmpty {
            components.queryItems = query
        }
        return components.url
    }
}

actor OoklaDirectory {
    static let shared = OoklaDirectory()

    private var cachedServer: OoklaServer?
    private var cachedAt: Date?

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) ip-menubar/1.0",
            "Accept": "*/*",
        ]
        return URLSession(configuration: config)
    }()

    func invalidate() {
        cachedServer = nil
        cachedAt = nil
    }

    func currentServer() async -> OoklaServer? {
        if let cachedServer, let cachedAt, Date().timeIntervalSince(cachedAt) < 300 {
            return cachedServer
        }

        let servers = await fetchServers()
        guard !servers.isEmpty else { return cachedServer }

        let picked = await pickFastest(from: Array(servers.prefix(6))) ?? servers.first
        cachedServer = picked
        cachedAt = Date()
        return picked
    }

    private func fetchServers() async -> [OoklaServer] {
        let urls = [
            URL(string: "https://www.speedtest.net/api/js/servers?engine=js&https_functional=true&limit=8")!,
            URL(string: "https://www.speedtest.net/api/js/servers?engine=js&limit=8")!,
        ]
        for url in urls {
            do {
                let (data, response) = try await session.data(from: url)
                guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
                    continue
                }
                let parsed = parseServers(data)
                if !parsed.isEmpty { return parsed }
            } catch {
                continue
            }
        }
        return []
    }

    private func parseServers(_ data: Data) -> [OoklaServer] {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return rows.compactMap { row in
            guard let host = (row["host"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !host.isEmpty
            else { return nil }
            let parts = host.split(separator: ":", omittingEmptySubsequences: false)
            let hostname: String
            let port: UInt16
            if parts.count >= 2, let parsedPort = UInt16(parts.last!) {
                hostname = parts.dropLast().joined(separator: ":")
                port = parsedPort
            } else {
                hostname = host
                port = 8080
            }
            guard !hostname.isEmpty else { return nil }
            let id = String(describing: row["id"] ?? hostname)
            let name = (row["name"] as? String) ?? hostname
            let country = (row["country"] as? String) ?? ""
            let sponsor = (row["sponsor"] as? String) ?? ""
            return OoklaServer(
                id: id,
                hostname: hostname,
                port: port,
                name: name,
                country: country,
                sponsor: sponsor
            )
        }
    }

    private func pickFastest(from servers: [OoklaServer]) async -> OoklaServer? {
        var best: (OoklaServer, Double)?
        for server in servers {
            if let ms = await OoklaHTTP.latency(to: server, session: session) {
                if best == nil || ms < best!.1 {
                    best = (server, ms)
                }
            }
        }
        return best?.0
    }
}

enum OoklaHTTP {
    static func latency(to server: OoklaServer, session: URLSession, samples: Int = 3) async -> Double? {
        let paths = ["/hello", "/latency.txt", "/speedtest/latency.txt"]
        var times: [Double] = []
        for path in paths {
            guard let url = server.url(path: path) else { continue }
            for _ in 0 ..< samples {
                var request = URLRequest(url: url)
                request.timeoutInterval = 2.5
                request.cachePolicy = .reloadIgnoringLocalCacheData
                let started = Date()
                do {
                    let (_, response) = try await session.data(for: request)
                    guard let http = response as? HTTPURLResponse, (200 ..< 500).contains(http.statusCode) else {
                        continue
                    }
                    times.append(Date().timeIntervalSince(started) * 1000)
                } catch {
                    continue
                }
            }
            if !times.isEmpty {
                break
            }
        }
        return times.min()
    }
}
