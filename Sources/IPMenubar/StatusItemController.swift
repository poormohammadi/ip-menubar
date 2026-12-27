import AppKit

@MainActor
final class StatusItemController: NSObject {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let configStore = ConfigStore()
    private let networkMonitor = NetworkMonitor()

    private var config: AppConfig = .default
    private var webResult: LookupResult?
    private var githubHTTPSResult: LookupResult?
    private var githubSSHResult: LookupResult?
    private var githubHTTPSInterface: String?
    private var githubSSHInterface: String?
    private var lastLookupFailed = false
    private var pingResult: PingResult?
    private var speedResult: SpeedResult?
    private var speedTestRunning = false
    private var speedTestFailed = false
    private var refreshInFlight = false
    private var timer: Timer?
    private var speedTimer: Timer?
    private var networkWork: DispatchWorkItem?
    private var lookupGeneration = 0

    private let webHeaderItem = NSMenuItem(title: "Web: looking up…", action: nil, keyEquivalent: "")
    private let webIPItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let githubHeaderItem = NSMenuItem(title: "GitHub: looking up…", action: nil, keyEquivalent: "")
    private let githubIPItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let githubSSHItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let matchItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let pingItem = NSMenuItem(title: "Ping  looking up…", action: nil, keyEquivalent: "")
    private let downloadItem = NSMenuItem(title: "Download  —", action: nil, keyEquivalent: "")
    private let uploadItem = NSMenuItem(title: "Upload  —", action: nil, keyEquivalent: "")
    private let speedTestItem = NSMenuItem(title: "Run Speed Test", action: #selector(runSpeedTest), keyEquivalent: "")
    private let copyWebItem = NSMenuItem(title: "Copy Web IP", action: #selector(copyWebIP), keyEquivalent: "")
    private let copyGitHubItem = NSMenuItem(title: "Copy GitHub IP", action: #selector(copyGitHubIP), keyEquivalent: "")
    private let refreshItem = NSMenuItem(title: "Refresh", action: #selector(refreshNow), keyEquivalent: "")
    private let openConfigItem = NSMenuItem(title: "Open Config", action: #selector(openConfig), keyEquivalent: "")
    private let enabledItem = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
    private let quitItem = NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q")

    func start() {
        config = configStore.load()
        buildMenu()
        applyVisibility()
        updateTitle()
        updateMenuState()

        configStore.onChange = { [weak self] newConfig in
            Task { @MainActor in
                self?.handleConfigChange(newConfig)
            }
        }
        configStore.startWatching()

        networkMonitor.onPathChange = { [weak self] in
            Task {
                await OoklaDirectory.shared.invalidate()
                await MainActor.run {
                    self?.scheduleNetworkRefresh()
                }
            }
        }
        networkMonitor.start()

        restartTimer()
        restartSpeedTimer()
        Task { await self.refresh() }
        if config.clampedSpeedTestSeconds != nil {
            Task { await self.performSpeedTest() }
        }
    }

    private func buildMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        for item in [webHeaderItem, webIPItem, githubHeaderItem, githubIPItem, githubSSHItem, matchItem, pingItem, downloadItem, uploadItem] {
            item.isEnabled = false
        }

        for item in [speedTestItem, copyWebItem, copyGitHubItem, refreshItem, openConfigItem, enabledItem, quitItem] {
            item.target = self
        }

        menu.addItem(webHeaderItem)
        menu.addItem(webIPItem)
        menu.addItem(githubHeaderItem)
        menu.addItem(githubIPItem)
        menu.addItem(githubSSHItem)
        menu.addItem(matchItem)
        menu.addItem(.separator())
        menu.addItem(pingItem)
        menu.addItem(downloadItem)
        menu.addItem(uploadItem)
        menu.addItem(speedTestItem)
        menu.addItem(.separator())
        menu.addItem(copyWebItem)
        menu.addItem(copyGitHubItem)
        menu.addItem(refreshItem)
        menu.addItem(openConfigItem)
        menu.addItem(.separator())
        menu.addItem(enabledItem)
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.font = NSFont.menuBarFont(ofSize: 13)
    }

    private func handleConfigChange(_ newConfig: AppConfig) {
        let intervalChanged = newConfig.clampedRefreshSeconds != config.clampedRefreshSeconds
        let speedIntervalChanged = newConfig.clampedSpeedTestSeconds != config.clampedSpeedTestSeconds
        config = newConfig
        applyVisibility()
        updateTitle()
        updateMenuState()
        if intervalChanged {
            restartTimer()
        }
        if speedIntervalChanged {
            restartSpeedTimer()
        }
    }

    private func applyVisibility() {
        statusItem.isVisible = config.enabled
    }

    private func restartTimer() {
        timer?.invalidate()
        let interval = config.clampedRefreshSeconds
        let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refresh()
            }
        }
        t.tolerance = min(5, interval / 5)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func restartSpeedTimer() {
        speedTimer?.invalidate()
        speedTimer = nil
        guard let interval = config.clampedSpeedTestSeconds else { return }
        let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.performSpeedTest()
            }
        }
        t.tolerance = min(30, interval / 5)
        RunLoop.main.add(t, forMode: .common)
        speedTimer = t
    }

    private func scheduleNetworkRefresh() {
        networkWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                await self?.refresh()
            }
        }
        networkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func refresh() async {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        lookupGeneration += 1
        let generation = lookupGeneration
        defer { refreshInFlight = false }

        async let web = IPLookupService.lookup()
        async let path = GitHubPathProbe.probe()
        async let ping = PingProbe.probe()
        let (webLookup, ghPath, pingLookup) = await (web, path, ping)
        guard generation == lookupGeneration else { return }

        let httpsLookup: LookupResult?
        if let iface = ghPath.httpsInterface {
            httpsLookup = await IPLookupService.lookup(interface: iface)
        } else {
            httpsLookup = nil
        }
        guard generation == lookupGeneration else { return }

        let sshLookup: LookupResult?
        if let sshIface = ghPath.sshInterface, sshIface != ghPath.httpsInterface {
            sshLookup = await IPLookupService.lookup(interface: sshIface)
        } else {
            sshLookup = httpsLookup
        }
        guard generation == lookupGeneration else { return }

        webResult = webLookup
        githubHTTPSResult = httpsLookup
        githubSSHResult = sshLookup
        githubHTTPSInterface = ghPath.httpsInterface
        githubSSHInterface = ghPath.sshInterface
        pingResult = pingLookup
        lastLookupFailed = webLookup == nil && httpsLookup == nil
        updateTitle()
        updateMenuState()
    }

    private var pathsMatch: Bool {
        guard let web = webResult, let github = githubHTTPSResult else { return false }
        return web.ip == github.ip
    }

    private func updateTitle() {
        let button = statusItem.button
        let ipTitle = ipTitleText()
        let extras = barExtras()
        if extras.isEmpty {
            button?.title = ipTitle
        } else {
            button?.title = "\(ipTitle)  \(extras)"
        }
        button?.toolTip = combinedTooltip()
    }

    private func ipTitleText() -> String {
        if lastLookupFailed {
            return "failed"
        }
        if webResult == nil, githubHTTPSResult == nil {
            return "IP …"
        }
        if config.showGitHub {
            return combinedTitle()
        }
        if let web = webResult {
            return compactTitle(for: web)
        }
        return "failed"
    }

    private func barExtras() -> String {
        var parts: [String] = []
        if config.showPing {
            if let ping = pingResult {
                parts.append(PingFormat.compact(ping.milliseconds))
            }
        }
        if config.showSpeed {
            if speedTestRunning {
                parts.append("testing…")
            } else if let speed = speedResult {
                parts.append(SpeedFormat.compact(speed))
            }
        }
        return parts.joined(separator: "  ")
    }

    private func combinedTitle() -> String {
        let web = webResult
        let github = githubHTTPSResult

        if let web, let github {
            let webPart = compactTitle(for: web)
            if web.ip == github.ip {
                return "\(webPart) = GH"
            }
            return "\(webPart) ≠ GH \(compactTitle(for: github))"
        }
        if let github {
            return "GH \(compactTitle(for: github))"
        }
        if let web {
            return "\(compactTitle(for: web)) ≠ GH failed"
        }
        return "failed"
    }

    private func combinedTooltip() -> String {
        var lines: [String] = []
        if let web = webResult {
            lines.append("Web \(tooltip(for: web))")
        } else {
            lines.append("Web failed")
        }
        if let github = githubHTTPSResult {
            let iface = githubHTTPSInterface.map { " via \($0)" } ?? ""
            lines.append("GitHub \(tooltip(for: github))\(iface)")
        } else {
            lines.append("GitHub failed")
        }
        if let ssh = githubSSHResult, ssh.ip != githubHTTPSResult?.ip {
            lines.append("Git SSH \(tooltip(for: ssh))")
        }
        if let ping = pingResult {
            lines.append("Ping \(PingFormat.compact(ping.milliseconds)) via \(ping.target) (\(ping.method))")
        }
        if let speed = speedResult {
            let server = speed.serverLabel.map { " via \($0)" } ?? ""
            lines.append("Down \(SpeedFormat.menuMbps(speed.downloadBps))  Up \(SpeedFormat.menuMbps(speed.uploadBps))\(server)")
        }
        return lines.joined(separator: "\n")
    }

    private func compactTitle(for result: LookupResult) -> String {
        var left: [String] = []
        if config.showFlag, let flag = CountryFlag.emoji(for: result.countryCode) {
            left.append(flag)
        }
        if config.showCountryCode {
            left.append(result.countryCode)
        }
        let prefix = left.joined(separator: " ")
        if config.showIP {
            if prefix.isEmpty { return result.ip }
            return "\(prefix)  \(result.ip)"
        }
        return prefix.isEmpty ? "IP" : prefix
    }

    private func tooltip(for result: LookupResult) -> String {
        [CountryFlag.emoji(for: result.countryCode), result.countryName, result.countryCode, result.ip]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func updateMenuState() {
        if let web = webResult {
            webHeaderItem.title = "Web  \(menuLabel(for: web))"
            webIPItem.title = web.ip
            webIPItem.isHidden = false
            copyWebItem.isEnabled = true
        } else {
            webHeaderItem.title = lastLookupFailed || githubHTTPSResult != nil ? "Web  failed" : "Web  looking up…"
            webIPItem.isHidden = true
            copyWebItem.isEnabled = false
        }

        if let github = githubHTTPSResult {
            let iface = githubHTTPSInterface.map { " · \($0)" } ?? ""
            githubHeaderItem.title = "GitHub HTTPS  \(menuLabel(for: github))\(iface)"
            githubIPItem.title = github.ip
            githubIPItem.isHidden = false
            copyGitHubItem.isEnabled = true
        } else {
            githubHeaderItem.title = webResult != nil ? "GitHub HTTPS  failed" : "GitHub  looking up…"
            githubIPItem.isHidden = true
            copyGitHubItem.isEnabled = false
        }

        if let ssh = githubSSHResult,
           let https = githubHTTPSResult,
           ssh.ip != https.ip
        {
            let iface = githubSSHInterface.map { " · \($0)" } ?? ""
            githubSSHItem.title = "GitHub SSH  \(menuLabel(for: ssh))  \(ssh.ip)\(iface)"
            githubSSHItem.isHidden = false
        } else {
            githubSSHItem.isHidden = true
        }

        if webResult == nil, githubHTTPSResult == nil {
            matchItem.isHidden = true
        } else if pathsMatch {
            matchItem.title = "Match — git push uses this IP"
            matchItem.isHidden = false
        } else {
            matchItem.title = "SPLIT — git push IP differs from web"
            matchItem.isHidden = false
        }

        if let ping = pingResult {
            pingItem.title = PingFormat.menu(ping)
        } else if webResult == nil, githubHTTPSResult == nil, !lastLookupFailed {
            pingItem.title = "Ping  looking up…"
        } else {
            pingItem.title = "Ping  failed"
        }

        if speedTestRunning {
            downloadItem.title = "Download  testing…"
            uploadItem.title = "Upload  testing…"
            speedTestItem.title = "Speed Test Running…"
            speedTestItem.isEnabled = false
        } else if let speed = speedResult {
            let server = speed.serverLabel.map { "  (\($0))" } ?? ""
            downloadItem.title = "Download  \(SpeedFormat.menuMbps(speed.downloadBps))\(server)"
            uploadItem.title = "Upload  \(SpeedFormat.menuMbps(speed.uploadBps))"
            speedTestItem.title = "Run Speed Test"
            speedTestItem.isEnabled = true
        } else {
            downloadItem.title = speedTestFailed ? "Download  failed" : "Download  —"
            uploadItem.title = speedTestFailed ? "Upload  failed" : "Upload  —"
            speedTestItem.title = "Run Speed Test"
            speedTestItem.isEnabled = true
        }

        enabledItem.state = config.enabled ? .on : .off
    }

    private func menuLabel(for result: LookupResult) -> String {
        let flag = CountryFlag.emoji(for: result.countryCode) ?? ""
        let name = result.countryName ?? result.countryCode
        return [flag, name, result.countryCode].filter { !$0.isEmpty }.joined(separator: " ")
    }

    @objc private func runSpeedTest() {
        Task { await performSpeedTest() }
    }

    private func performSpeedTest() async {
        guard !speedTestRunning else { return }
        speedTestRunning = true
        speedTestFailed = false
        updateTitle()
        updateMenuState()

        let result = await SpeedTestService.run()
        speedTestRunning = false
        if let result {
            speedResult = result
            speedTestFailed = false
        } else {
            speedTestFailed = true
        }
        updateTitle()
        updateMenuState()
    }

    @objc private func copyWebIP() {
        copyToPasteboard(webResult?.ip)
    }

    @objc private func copyGitHubIP() {
        copyToPasteboard(githubHTTPSResult?.ip)
    }

    private func copyToPasteboard(_ value: String?) {
        guard let value else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
    }

    @objc private func refreshNow() {
        Task { await refresh() }
    }

    @objc private func openConfig() {
        configStore.ensureFileExists()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-t", ConfigStore.fileURL.path]
        try? process.run()
    }

    @objc private func toggleEnabled() {
        config.enabled.toggle()
        configStore.save(config)
        applyVisibility()
        updateMenuState()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
