import PalmpadKit
import Network
import Observation

/// Browses Bonjour for helpers on the local network.
///
/// `@Observable` (Swift's Observation macro, iOS 17+) makes SwiftUI re-render any view
/// that reads a property of this object whenever that property changes. No
/// `@Published` boilerplate needed.
///
/// Runs on the main queue so its callbacks can touch UI state directly.
@Observable
final class Discovery {
    static let shared = Discovery()

    private(set) var results: [NWBrowser.Result] = []
    private(set) var status = "Searching…"

    @ObservationIgnored private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: PalmpadKit.bonjourServiceType, domain: nil), using: .palmpadTCP())
        browser.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.status = "Searching…"
            case .waiting(let error):
                // Most common cause: Local Network permission denied in Settings, Privacy.
                self?.status = "Browse error: \(error.localizedDescription)"
            case .failed(let error):
                // A failed browser never recovers on its own: start a new one shortly.
                self?.status = "Browse error: \(error.localizedDescription)"
                self?.browser?.cancel()
                self?.browser = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.start() }
            default:
                break
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.results = results.sorted { $0.displayName < $1.displayName }
            if results.isEmpty { self?.status = "No Mac found. Is the helper running on the same Wi-Fi?" }
        }
        browser.start(queue: .main)
        self.browser = browser
    }
}

extension NWBrowser.Result {
    var displayName: String {
        if case let .service(name, _, _, _) = endpoint { return name }
        return "\(endpoint)"
    }
}
