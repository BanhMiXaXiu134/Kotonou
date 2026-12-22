import Foundation
import Network
import Observation

public protocol NetworkConnectivityProviding: Sendable {
    func currentIsConnected() async -> Bool
}

private final class PathMonitorBox: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.kotonou.network.monitor", qos: .utility)

    init() {}

    func start(onUpdate: @escaping @Sendable (Bool) -> Void) {
        monitor.pathUpdateHandler = { path in
            onUpdate(path.status == .satisfied)
        }
        monitor.start(queue: queue)
    }

    func cancel() {
        monitor.cancel()
    }
}

@MainActor
@Observable
public final class NetworkReachabilityMonitor: NetworkConnectivityProviding {
    public private(set) var isConnected: Bool = true
    private nonisolated let box = PathMonitorBox()

    public init() {
        box.start { [weak self] satisfied in
            Task { @MainActor [weak self] in
                self?.isConnected = satisfied
            }
        }
    }

    deinit {
        box.cancel()
    }

    public func currentIsConnected() async -> Bool {
        isConnected
    }
}
