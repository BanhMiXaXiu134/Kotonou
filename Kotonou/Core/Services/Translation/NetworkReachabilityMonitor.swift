import Foundation
import Network
import Observation

public protocol NetworkConnectivityProviding: Sendable {
    func currentIsConnected() async -> Bool
}

private final class PathMonitorBox: @unchecked Sendable {
    private let monitor: NWPathMonitor
    private let queue = DispatchQueue(label: "com.kotonou.network.monitor", qos: .utility)

    init(onUpdate: @escaping @Sendable (Bool) -> Void) {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            onUpdate(path.status == .satisfied)
        }
        monitor.start(queue: queue)
        self.monitor = monitor
    }

    func cancel() {
        monitor.cancel()
    }
}

@MainActor
@Observable
public final class NetworkReachabilityMonitor: NetworkConnectivityProviding {
    public private(set) var isConnected: Bool = true
    private nonisolated(unsafe) var box: PathMonitorBox?

    public init() {
        self.box = PathMonitorBox { [weak self] satisfied in
            Task { @MainActor [weak self] in
                self?.isConnected = satisfied
            }
        }
    }

    deinit {
        box?.cancel()
    }

    public func currentIsConnected() async -> Bool {
        isConnected
    }
}
