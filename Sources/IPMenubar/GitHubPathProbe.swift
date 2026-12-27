import Foundation

struct GitHubPath: Equatable {
    var httpsInterface: String?
    var sshInterface: String?
}

enum GitHubPathProbe {
    static func probe() async -> GitHubPath {
        async let github = interfaceForHost("github.com")
        async let sshHost = interfaceForHost("ssh.github.com")
        let (https, ssh) = await (github, sshHost)
        return GitHubPath(httpsInterface: https, sshInterface: ssh ?? https)
    }

    /// Kernel route only. Hostname is resolved via Cloudflare DoH so this app
    /// never opens a socket to GitHub (no TCP/TLS/API, no account).
    private static func interfaceForHost(_ host: String) async -> String? {
        guard let ip = await resolveIPv4ViaCloudflare(host) else { return nil }
        return await routeInterface(ip: ip)
    }

    private static func resolveIPv4ViaCloudflare(_ host: String) async -> String? {
        var components = URLComponents(string: "https://1.1.1.1/dns-query")
        components?.queryItems = [
            URLQueryItem(name: "name", value: host),
            URLQueryItem(name: "type", value: "A"),
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 4
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let answers = obj["Answer"] as? [[String: Any]]
            else { return nil }
            for answer in answers {
                if let type = answer["type"] as? Int, type != 1 { continue }
                if let ip = answer["data"] as? String, isIPv4(ip) {
                    return ip
                }
            }
        } catch {
            return nil
        }
        return nil
    }

    private static func isIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let n = Int(part) else { return false }
            return (0 ... 255).contains(n)
        }
    }

    private static func routeInterface(ip: String) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Self.runRouteGet(ip: ip))
            }
        }
    }

    private static func runRouteGet(ip: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/route")
        process.arguments = ["-n", "get", ip]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        guard let body = String(data: data, encoding: .utf8) else { return nil }
        for line in body.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("interface:") else { continue }
            let name = trimmed.dropFirst("interface:".count).trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : String(name)
        }
        return nil
    }
}
