import Foundation
import Network

final class NetworkMonitor: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.ali.ip-menubar.path")
    var onPathChange: (() -> Void)?
    private var started = false
    private var ignoreFirst = true

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.ignoreFirst {
                    self.ignoreFirst = false
                    return
                }
                self.onPathChange?()
            }
        }
        monitor.start(queue: queue)
    }

    func stop() {
        monitor.cancel()
        started = false
    }
}
