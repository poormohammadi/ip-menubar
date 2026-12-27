import Foundation
import Network

struct PingResult: Equatable {
    var milliseconds: Double
    var target: String
    var method: String
}

enum PingProbe {
    static func probe() async -> PingResult? {
        if let server = await OoklaDirectory.shared.currentServer() {
            if let http = await httpPing(server) {
                return http
            }
            if let icmp = await icmpPing(host: server.hostname, label: server.shortLabel) {
                return icmp
            }
            if let tcp = await tcpPing(host: server.hostname, port: server.port, label: server.shortLabel) {
                return tcp
            }
        }
        if let icmp = await icmpPing(host: "1.1.1.1", label: "1.1.1.1") {
            return icmp
        }
        return await tcpPing(host: "1.1.1.1", port: 443, label: "1.1.1.1")
    }

    private static func httpPing(_ server: OoklaServer) async -> PingResult? {
        let session: URLSession = {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 3
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.httpAdditionalHeaders = [
                "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) ip-menubar/1.0",
            ]
            return URLSession(configuration: config)
        }()
        guard let ms = await OoklaHTTP.latency(to: server, session: session, samples: 3) else {
            return nil
        }
        return PingResult(milliseconds: ms, target: server.shortLabel, method: "speedtest")
    }

    private static func icmpPing(host: String, label: String) async -> PingResult? {
        guard let output = await runPing(host: host) else { return nil }
        guard let ms = parsePingMilliseconds(output) else { return nil }
        return PingResult(milliseconds: ms, target: label, method: "icmp")
    }

    private static func runPing(host: String) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/sbin/ping")
                process.arguments = ["-c", "1", "-W", "1500", "-n", host]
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
                continuation.resume(returning: String(data: data, encoding: .utf8))
            }
        }
    }

    private static func parsePingMilliseconds(_ output: String) -> Double? {
        if let timeRange = output.range(of: "time=") {
            let rest = output[timeRange.upperBound...]
            let number = rest.prefix { $0.isNumber || $0 == "." }
            if let ms = Double(number) { return ms }
        }
        if let avgLine = output.split(whereSeparator: \.isNewline).last(where: { $0.contains("round-trip") || $0.contains("round trip") }) {
            let parts = avgLine.split(separator: "=")
            if parts.count >= 2 {
                let stats = parts[1].split(separator: "/")
                if stats.count >= 2, let avg = Double(stats[1].trimmingCharacters(in: .letters.union(.whitespaces))) {
                    return avg
                }
            }
        }
        return nil
    }

    private static func tcpPing(host: String, port: UInt16, label: String) async -> PingResult? {
        guard let ms = await TCPConnectTimer.milliseconds(host: host, port: port) else { return nil }
        return PingResult(milliseconds: ms, target: label, method: "tcp")
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

private final class TCPConnectTimer: @unchecked Sendable {
    static func milliseconds(host: String, port: UInt16) async -> Double? {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return nil }
        return await withCheckedContinuation { continuation in
            let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
            let once = OnceFlag()
            let started = Date()

            let finish: @Sendable (Double?) -> Void = { value in
                guard once.take() else { return }
                connection.cancel()
                continuation.resume(returning: value)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(Date().timeIntervalSince(started) * 1000)
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: DispatchQueue.global(qos: .utility))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                finish(nil)
            }
        }
    }
}

enum PingFormat {
    static func compact(_ ms: Double) -> String {
        if ms < 10 {
            return String(format: "%.1fms", ms)
        }
        return String(format: "%.0fms", ms)
    }

    static func menu(_ result: PingResult) -> String {
        "Ping  \(compact(result.milliseconds))  (\(result.target))"
    }
}
