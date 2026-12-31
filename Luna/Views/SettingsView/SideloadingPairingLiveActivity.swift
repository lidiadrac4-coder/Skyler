import ActivityKit
import Foundation
import UIKit

@available(iOS 16.1, *)
@MainActor
final class SideloadingPairingLiveActivity {
    static let shared = SideloadingPairingLiveActivity()

    private typealias PairingActivity = Activity<SideloadingPairingActivityAttributes>
    private typealias ContentState = SideloadingPairingActivityAttributes.ContentState

    nonisolated static let hasWidgetExtension: Bool = {
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let urls = try? FileManager.default.contentsOfDirectory(
                at: plugins, includingPropertiesForKeys: nil) else { return false }
        return urls.contains { $0.pathExtension == "appex" }
    }()

    nonisolated static var isAvailable: Bool {
        hasWidgetExtension && ActivityAuthorizationInfo().areActivitiesEnabled
    }

    private static let pairedHold: Duration = .seconds(15)

    private var activity: PairingActivity?
    private var queue: Task<Void, Never>?
    private var hold: Task<Void, Never>?

    private init() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hold?.cancel() }
        }
    }

    /// Start while Luna is foregrounded, before the user switches to Settings.
    func start() async -> Bool {
        guard Self.isAvailable else { return false }
        var started = false
        await enqueue { [self] in
            await endAll()
            do {
                if #available(iOS 16.2, *) {
                    activity = try await PairingActivity.request(
                        attributes: SideloadingPairingActivityAttributes(),
                        content: Self.content(Self.waitingState),
                        pushType: nil
                    )
                } else {
                    activity = try await PairingActivity.request(
                        attributes: SideloadingPairingActivityAttributes(),
                        contentState: Self.waitingState,
                        pushType: nil
                    )
                }
                started = true
            } catch {
                activity = nil
                started = false
            }
        }
        return started
    }

    /// Update the activity and raise a banner/Dynamic Island alert with the code.
    func show(code: String) async {
        await enqueue { [self] in
            guard let activity else { return }
            let state = ContentState(
                stage: .code(code),
                title: "Pandora pairing code",
                detail: "Type this code into the prompt in iOS Settings."
            )
            if #available(iOS 16.2, *) {
                let content = Self.content(state)
                await activity.update(content, alertConfiguration: Self.alert(for: content))
            } else {
                await activity.update(using: state)
            }
        }
    }

    func codeRefused() async {
        await enqueue { [self] in
            guard let activity else { return }
            let state = ContentState(
                stage: .refused,
                title: "That code didn't match",
                detail: "Tap Pair with Pandora again in Settings to request a new code."
            )
            if #available(iOS 16.2, *) {
                let content = Self.content(state)
                await activity.update(content, alertConfiguration: Self.alert(for: content))
            } else {
                await activity.update(using: state)
            }
        }
    }

    func finish(paired: Bool) async {
        await enqueue { [self] in
            guard let activity else { return }
            self.activity = nil

            let app = UIApplication.shared
            if paired, app.applicationState != .active {
                let wait = Task { _ = try? await Task.sleep(for: Self.pairedHold) }
                hold = wait
                let background = app.beginBackgroundTask { wait.cancel() }
                let state = ContentState(
                    stage: .paired,
                    title: "Paired",
                    detail: "Tap to return to Pandora."
                )
                if #available(iOS 16.2, *) {
                    let content = Self.content(state)
                    await activity.update(content, alertConfiguration: Self.alert(for: content))
                } else {
                    await activity.update(using: state)
                }
                await wait.value
                hold = nil
                if #available(iOS 16.2, *) { await activity.end(nil, dismissalPolicy: .immediate) } else { await activity.end(using: nil, dismissalPolicy: .immediate) }
                app.endBackgroundTask(background)
            } else {
                if #available(iOS 16.2, *) {
                    await activity.end(nil, dismissalPolicy: .immediate)
                } else {
                    await activity.end(using: nil, dismissalPolicy: .immediate)
                }
            }
        }
    }

    func endLeftovers() async {
        guard Self.hasWidgetExtension else { return }
        await enqueue { [self] in await endAll() }
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) async {
        let previous = queue
        let next = Task {
            await previous?.value
            await operation()
        }
        queue = next
        await next.value
    }

    private func endAll() async {
        activity = nil
        for leftover in PairingActivity.activities {
            if #available(iOS 16.2, *) { await leftover.end(nil, dismissalPolicy: .immediate) } else { await leftover.end(using: nil, dismissalPolicy: .immediate) }
        }
    }

    @available(iOS 16.2, *)
    private static func content(_ state: ContentState) -> ActivityContent<ContentState> {
        ActivityContent(state: state, staleDate: nil)
    }

    @available(iOS 16.2, *)
    private static func alert(for content: ActivityContent<ContentState>) -> AlertConfiguration {
        AlertConfiguration(
            title: LocalizedStringResource(String.LocalizationValue(content.state.title)),
            body: LocalizedStringResource(String.LocalizationValue(content.state.detail)),
            sound: .default
        )
    }

    private static var waitingState: ContentState {
        ContentState(
            stage: .waiting,
            title: "Pair in Settings",
            detail: "Privacy & Security → Developer Mode → Pair with Pandora."
        )
    }
}
