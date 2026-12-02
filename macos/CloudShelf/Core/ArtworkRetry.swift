import Network
import Observation
import SwiftUI

/// When missing artwork is worth another try, for the whole app: Android's `ArtworkRetryScope`.
/// `generation` rises when the app comes to the front and when the network comes back. A view
/// that still has no image loads again. A loaded image is never reloaded. No timer, no polling.
@Observable
final class ArtworkRetry {
    static let shared = ArtworkRetry()

    private(set) var generation = 0

    @ObservationIgnored private let monitor: NWPathMonitor?
    @ObservationIgnored private var path: PathState?

    /// What of a network path decides a retry.
    nonisolated struct PathState: Equatable, Sendable {
        var isSatisfied: Bool
        /// Names of the interfaces the path can use. A VPN coming up adds one while the path
        /// stays satisfied, and a server on a tailnet is reachable only from then.
        var interfaces: Set<String> = []
    }

    /// `watching: false` leaves out the system observers, for tests.
    init(watching: Bool = true) {
        monitor = watching ? NWPathMonitor() : nil
        guard let monitor else { return }
        NotificationCenter.default.addObserver(forName: Self.didBecomeActive, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.bump() }
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let state = PathState(isSatisfied: path.status == .satisfied, interfaces: Set(path.availableInterfaces.map(\.name)))
            Task { @MainActor in self?.pathChanged(to: state) }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    func bump() {
        generation += 1
    }

    func pathChanged(to state: PathState) {
        defer { path = state }
        if Self.shouldRetry(from: path, to: state), Self.isInFront { bump() }
    }

    /// True when the path became usable, or a usable path gained an interface. The first
    /// report only sets the baseline: images are loading for the first time then anyway.
    nonisolated static func shouldRetry(from old: PathState?, to new: PathState) -> Bool {
        guard let old, new.isSatisfied else { return false }
        return !old.isSatisfied || !new.interfaces.isSubset(of: old.interfaces)
    }

    #if os(macOS)
    private static let didBecomeActive = NSApplication.didBecomeActiveNotification
    private static var isInFront: Bool { true }
    #else
    private static let didBecomeActive = UIApplication.didBecomeActiveNotification
    /// A network change in the background waits for the app to come back, which bumps by itself.
    private static var isInFront: Bool { UIApplication.shared.applicationState != .background }
    #endif
}
