//
// Created by Nitish Yadav on 15/12/22.
//

import Foundation
import Network

class Browser {
    private let retryDelay: TimeInterval = 2
    private var browser: NWBrowser?
    private var onChange: (([NWEndpoint]) -> Void)?

    /// function to search for controllers ("_openbot._tcp."); the handler gets all that are available now.
    func start(onChange: @escaping ([NWEndpoint]) -> Void) {
        self.onChange = onChange
        if browser == nil {
            search()
        }
    }

    private func search() {
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let newBrowser = NWBrowser(for: .bonjour(type: "_openbot._tcp.", domain: nil), using: parameters)
        browser = newBrowser

        newBrowser.stateUpdateHandler = { [weak self, weak newBrowser] newState in
            guard let self = self, let newBrowser = newBrowser, newBrowser === self.browser else { return }
            switch newState {
            case .failed(let error), .waiting(let error):
                // Also happens while the local network permission is not granted yet, so keep trying.
                print("Search for controllers stopped: \(error)")
                self.restart()
            default:
                break
            }
        }
        newBrowser.browseResultsChangedHandler = { [weak self, weak newBrowser] results, _ in
            guard let self = self, let newBrowser = newBrowser, newBrowser === self.browser else { return }
            self.onChange?(results.map { $0.endpoint })
        }
        newBrowser.start(queue: .main)
    }

    /// A cancelled browser cannot be started again, so every search uses a new one.
    private func restart() {
        browser?.cancel()
        browser = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay) { [weak self] in
            guard let self = self, self.browser == nil else { return }
            self.search()
        }
    }
}
