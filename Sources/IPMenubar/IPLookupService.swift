import Foundation

struct LookupResult: Equatable {
    var ip: String
    var countryCode: String
    var countryName: String?
}

enum IPLookupService {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 6
        config.httpAdditionalHeaders = [
            "User-Agent": "ip-menubar/1.0",
            "Accept": "*/*",
        ]
        return URLSession(configuration: config)
    }()

    private enum Provider {
        case json(URL)
        case cloudflareTrace(URL)

        var url: URL {
            switch self {
            case let .json(url), let .cloudflareTrace(url):
                return url
            }
        }
    }

    /// Tried in order; first successful IP+country wins.
    private static let providers: [Provider] = [
        .json(URL(string: "https://ifconfig.co/json")!),
        .json(URL(string: "https://ipwho.is/")!),
        .json(URL(string: "https://ipinfo.io/json")!),
        .json(URL(string: "https://get.geojs.io/v1/ip/geo.json")!),
        .json(URL(string: "https://api.country.is/")!),
        .cloudflareTrace(URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!),
        .json(URL(string: "https://api.myip.com")!),
        .json(URL(string: "https://freeipapi.com/api/json")!),
        .json(URL(string: "https://ip.seeip.org/geoip")!),
        .json(URL(string: "https://ipapi.co/json")!),
    ]

    static func lookup(interface: String? = nil) async -> LookupResult? {
        for provider in providers {
            let result: LookupResult?
            if let interface {
                result = await fetchViaCurl(provider, interface: interface)
            } else {
                result = await fetch(provider)
            }
            if let result {
                return result
            }
        }
        return nil
    }

    private static func fetchViaCurl(_ provider: Provider, interface: String) async -> LookupResult? {
        guard let data = await CurlTransport.get(url: provider.url.absoluteString, interface: interface) else {
            return nil
        }
        switch provider {
        case .json:
            return parseJSON(data)
        case .cloudflareTrace:
            return parseCloudflareTrace(data)
        }
    }

    private static func fetch(_ provider: Provider) async -> LookupResult? {
        do {
            let (data, response) = try await session.data(from: provider.url)
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
                return nil
            }
            switch provider {
            case .json:
                return parseJSON(data)
            case .cloudflareTrace:
                return parseCloudflareTrace(data)
            }
        } catch {
            return nil
        }
    }

    private static func parseJSON(_ data: Data) -> LookupResult? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let success = obj["success"] as? Bool, success == false {
            return nil
        }
        if let status = obj["status"] as? String, status.lowercased() == "fail" {
            return nil
        }

        let ip = firstString(in: obj, keys: ["ip", "query", "ip_addr", "ipAddress", "address", "geoplugin_request"])
        guard let ip, !ip.isEmpty else { return nil }

        var code = firstString(in: obj, keys: ["country_iso", "country_code", "countryCode", "cc", "geoplugin_countryCode"])
        let country = firstString(in: obj, keys: ["country"])
        if code == nil, let country, isISOCountryCode(country) {
            code = country
        }
        guard let rawCode = code.flatMap({ normalizeCountryCode($0) }) else { return nil }

        let name = firstString(in: obj, keys: ["country_name", "countryName", "geoplugin_countryName"])
            ?? country.flatMap { isISOCountryCode($0) ? nil : $0 }

        return LookupResult(ip: ip, countryCode: rawCode, countryName: name)
    }

    private static func parseCloudflareTrace(_ data: Data) -> LookupResult? {
        guard let body = String(data: data, encoding: .utf8) else { return nil }
        var ip: String?
        var loc: String?
        for line in body.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0]
            let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if key == "ip" { ip = value }
            if key == "loc" { loc = value }
        }
        guard let ip, !ip.isEmpty, let code = loc.flatMap({ normalizeCountryCode($0) }) else {
            return nil
        }
        return LookupResult(ip: ip, countryCode: code, countryName: nil)
    }

    private static func firstString(in obj: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = obj[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    private static func isISOCountryCode(_ value: String) -> Bool {
        normalizeCountryCode(value) != nil
    }

    private static func normalizeCountryCode(_ value: String) -> String? {
        let code = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.count == 2, code.unicodeScalars.allSatisfy({ CharacterSet.uppercaseLetters.contains($0) }) else {
            return nil
        }
        return code
    }
}

enum CurlTransport {
    static func get(url: String, interface: String) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                process.arguments = [
                    "-sS", "--fail", "--max-time", "4",
                    "--noproxy", "*",
                    "--interface", interface,
                    "-A", "ip-menubar/1.0",
                    "-H", "Accept: */*",
                    url,
                ]
                let stdout = Pipe()
                process.standardOutput = stdout
                process.standardError = Pipe()
                do {
                    try process.run()
                    process.waitUntilExit()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                guard process.terminationStatus == 0, !data.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: data)
            }
        }
    }
}

enum CountryFlag {
    static func emoji(for countryCode: String) -> String? {
        let code = countryCode.uppercased()
        guard code.count == 2 else { return nil }
        var result = ""
        for scalar in code.unicodeScalars {
            guard let flag = UnicodeScalar(127397 + scalar.value) else { return nil }
            result.unicodeScalars.append(flag)
        }
        return result
    }
}
