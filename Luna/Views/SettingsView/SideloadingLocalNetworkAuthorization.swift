import Foundation
import Network
import UIKit
import dnssd

/// Explicitly obtains the Local Network permission before Luna starts its
/// pairing keep-alive and host listener. Publishing and browsing a throwaway
/// Bonjour service makes the system permission prompt deterministic.
@MainActor
final class SideloadingLocalNetworkAuthorization {
    private let probeType = "_luna-pairing-probe._tcp"
    private var browser: NWBrowser?
    private var listener: NWListener?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var observers: [NSObjectProtocol] = []
    private var policyDenied = false
    private var awayForAlert = false
    private var pendingDenial: DispatchWorkItem?

    func request(timeout: TimeInterval = 60) async -> Bool {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = true

            let listener = try? NWListener(using: parameters)
            listener?.service = NWListener.Service(name: "LunaPairingProbe", type: probeType)
            listener?.newConnectionHandler = { $0.cancel() }
            listener?.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    Task { @MainActor in self?.finish(false) }
                }
            }
            self.listener = listener

            let browser = NWBrowser(for: .bonjour(type: probeType, domain: nil), using: parameters)
            browser.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in self?.browserChanged(state) }
            }
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                guard !results.isEmpty else { return }
                Task { @MainActor in self?.finish(true) }
            }
            self.browser = browser

            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.appResigned() }
                },
                center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.appActivated() }
                }
            ]

            listener?.start(queue: .main)
            browser.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish(false)
            }
        }
    }

    private func browserChanged(_ state: NWBrowser.State) {
        switch state {
        case .failed:
            finish(false)
        case .ready:
            policyDenied = false
            awayForAlert = false
            cancelDenial()
        case .waiting(let error):
            guard case let .dns(code) = error,
                  Int(code) == Int(kDNSServiceErr_PolicyDenied) else { return }
            if !policyDenied {
                policyDenied = true
                awayForAlert = false
                scheduleDenial(after: 2)
            }
        default:
            break
        }
    }

    private func appResigned() {
        guard policyDenied else { return }
        awayForAlert = true
        cancelDenial()
    }

    private func appActivated() {
        guard policyDenied, awayForAlert else { return }
        awayForAlert = false
        scheduleDenial(after: 4)
    }

    private func scheduleDenial(after delay: TimeInterval) {
        cancelDenial()
        guard UIApplication.shared.applicationState == .active else {
            awayForAlert = true
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.policyDenied else { return }
            self.finish(false)
        }
        pendingDenial = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelDenial() {
        pendingDenial?.cancel()
        pendingDenial = nil
    }

    private func finish(_ authorized: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: authorized)
        cancelDenial()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        browser?.cancel()
        browser = nil
        listener?.cancel()
        listener = nil
    }
}
