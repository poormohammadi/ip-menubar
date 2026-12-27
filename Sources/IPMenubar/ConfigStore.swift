import Darwin
import Foundation

struct AppConfig: Codable, Equatable {
    var enabled: Bool
    var refreshSeconds: Int
    var showFlag: Bool
    var showCountryCode: Bool
    var showIP: Bool
    var showGitHub: Bool
    var showPing: Bool
    var showSpeed: Bool
    var speedTestSeconds: Int

    static let `default` = AppConfig(
        enabled: true,
        refreshSeconds: 60,
        showFlag: true,
        showCountryCode: true,
        showIP: true,
        showGitHub: true,
        showPing: true,
        showSpeed: true,
        speedTestSeconds: 0
    )

    var clampedRefreshSeconds: TimeInterval {
        TimeInterval(min(max(refreshSeconds, 2), 3600))
    }

    var clampedSpeedTestSeconds: TimeInterval? {
        guard speedTestSeconds > 0 else { return nil }
        return TimeInterval(min(max(speedTestSeconds, 60), 86_400))
    }

    init(
        enabled: Bool,
        refreshSeconds: Int,
        showFlag: Bool,
        showCountryCode: Bool,
        showIP: Bool,
        showGitHub: Bool,
        showPing: Bool,
        showSpeed: Bool,
        speedTestSeconds: Int
    ) {
        self.enabled = enabled
        self.refreshSeconds = refreshSeconds
        self.showFlag = showFlag
        self.showCountryCode = showCountryCode
        self.showIP = showIP
        self.showGitHub = showGitHub
        self.showPing = showPing
        self.showSpeed = showSpeed
        self.speedTestSeconds = speedTestSeconds
    }

    init(from decoder: Decoder) throws {
        let defaults = AppConfig.default
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
        refreshSeconds = try container.decodeIfPresent(Int.self, forKey: .refreshSeconds) ?? defaults.refreshSeconds
        showFlag = try container.decodeIfPresent(Bool.self, forKey: .showFlag) ?? defaults.showFlag
        showCountryCode = try container.decodeIfPresent(Bool.self, forKey: .showCountryCode) ?? defaults.showCountryCode
        showIP = try container.decodeIfPresent(Bool.self, forKey: .showIP) ?? defaults.showIP
        showGitHub = try container.decodeIfPresent(Bool.self, forKey: .showGitHub) ?? defaults.showGitHub
        showPing = try container.decodeIfPresent(Bool.self, forKey: .showPing) ?? defaults.showPing
        showSpeed = try container.decodeIfPresent(Bool.self, forKey: .showSpeed) ?? defaults.showSpeed
        speedTestSeconds = try container.decodeIfPresent(Int.self, forKey: .speedTestSeconds) ?? defaults.speedTestSeconds
    }
}

final class ConfigStore: @unchecked Sendable {
    static let directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/ip-menubar", isDirectory: true)

    static var fileURL: URL {
        directory.appendingPathComponent("config.json")
    }

    var onChange: ((AppConfig) -> Void)?

    private var dirSource: DispatchSourceFileSystemObject?
    private var dirFD: Int32 = -1
    private var lastConfig: AppConfig = .default
    private var reloadWork: DispatchWorkItem?

    func load() -> AppConfig {
        let url = Self.fileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            lastConfig = .default
            return lastConfig
        }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode(AppConfig.self, from: data)
            lastConfig = decoded
            return decoded
        } catch {
            return lastConfig
        }
    }

    func save(_ config: AppConfig) {
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(config)
            let tmp = Self.directory.appendingPathComponent("config.json.tmp")
            try data.write(to: tmp, options: .atomic)
            let dest = Self.fileURL
            if FileManager.default.fileExists(atPath: dest.path) {
                _ = try FileManager.default.replaceItemAt(dest, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: dest)
            }
            lastConfig = config
        } catch {
            NSLog("ip-menubar: failed to save config: %@", error.localizedDescription)
        }
    }

    func ensureFileExists() {
        if !FileManager.default.fileExists(atPath: Self.fileURL.path) {
            save(load())
        }
    }

    func startWatching() {
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        stopWatching()

        let fd = open(Self.directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        dirFD = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.scheduleReload()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        dirSource = source
    }

    func stopWatching() {
        dirSource?.cancel()
        dirSource = nil
        dirFD = -1
    }

    private func scheduleReload() {
        reloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.reloadFromDisk()
        }
        reloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private func reloadFromDisk() {
        let config = load()
        onChange?(config)
    }
}
