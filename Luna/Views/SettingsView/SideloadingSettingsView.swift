import SwiftUI
import SideSign
import AnisetteKit
import Security
import UIKit
import ZIPFoundation
import CryptoKit
import UniformTypeIdentifiers
import UserNotifications

struct SavedAppleDeveloperAccount: Codable, Identifiable {
    var id: String { appleID.lowercased() + "|" + team.identifier }
    let appleID: String
    let authSession: AuthSession
    let team: Team
    var appIDs: [AppID]
    var quotaUpdatedAt: Date?
}

@MainActor
final class SideloadingAppleAccountService: ObservableObject {
    /// One shared instance for the app's lifetime: the Apple session
    /// must not depend on the Sideloading settings page staying in
    /// the navigation stack. Previously the view owned the service
    /// via @StateObject, so leaving the page destroyed it and the
    /// session had to be rebuilt from Keychain records that were
    /// not all written on every sign-in path (see init/signIn).
    static let shared = SideloadingAppleAccountService()

    @Published var appleID = ""
    @Published var password = ""
    @Published var status = "Apple Account is not connected."
    @Published var isSigningIn = false
    @Published var rememberPassword = false
    @Published var twoFactorRequest: TwoFactorRequest?
    @Published var verificationCode = ""
    @Published var teams: [Team] = []
    @Published var selectedTeam: Team?
    @Published private(set) var authenticatedSession: AuthSession?
    @Published var signingStatus = "No signing certificate or provisioning profile created."
    @Published var isUpdatingLuna = false
    /// Which in-place install is running, so the Update and Refresh App
    /// buttons can each show their own progress state. Only Update
    /// downloads the latest release; Refresh re-signs the cached copy
    /// of the already installed build and never fetches a newer one.
    /// Both then share the sign -> install pipeline with fresh
    /// provisioning profiles so the signing expiry actually moves.
    enum LunaInstallMode: Equatable {
        case update
        case refresh
    }
    @Published private(set) var activeInstallMode: LunaInstallMode?
    @Published private(set) var updateDownloadProgress: Double?
    @Published private(set) var signingExpiryStatus = "No signing certificate or provisioning profile stored yet."
    @Published private(set) var savedAccounts: [SavedAppleDeveloperAccount] = []
    @Published var quotaStatus = "Sign in to see App ID usage for each Apple Account."
    /// Manually pasted device UDID, so signing/device registration
    /// does not depend on pairing succeeding first. Stored in Keychain.
    @Published var manualDeviceUDID = ""
    @Published private(set) var manualUDIDStatus = "No manual UDID saved."
    @Published private(set) var isRefreshingQuotas = false
    private var isRestoringSession = false
    private var lastSessionValidationDate: Date?

    // SideSign's GrandSlam SRP requests carry the new Xcode client-app
    // identity headers, but its 2FA verify/resend requests
    // (makeTwoFactorAuthRequest) do not, and Apple now answers those
    // with HTTP 434 / "wrong code" even for the correct code. Inject
    // the same identity headers at the URLSession layer for Apple's
    // auth endpoints only.
    //
    // That per-session protocol alone was NOT enough, and is why HTTP
    // 503 kept repeating: anisette provisioning (the GrandSlam
    // lookup / midStartProvisioning / midFinishProvisioning POSTs
    // AnisetteKit makes whenever there is no stored ADI blob, i.e.
    // every fresh identity) does not go through this session at all.
    // AnisetteKit sends those through URLSession.shared with the raw
    // default client-info "<MacBookPro18,3> <macOS;26.6;25F84> ...",
    // and Apple's GrandSlam edge answers any POST whose
    // X-MMe-Client-Info OS token is written "macOS" (instead of
    // "Mac OS X") with a 503 HTML page before any credential is
    // checked. A protocolClasses entry only reaches sessions built
    // from that configuration; URLProtocol.registerClass is the
    // registration that reaches URLSession.shared. Both are needed:
    // registerClass for AnisetteKit's shared-session provisioning,
    // protocolClasses (first, so it is consulted before the system
    // HTTP protocol) for the DeveloperPortal session SideSign was
    // handed, which it does use for SRP/2FA/portal requests.
    private let portal = DeveloperPortal(session: SideloadingAppleAccountService.makeAppleAuthSession())

    private static func makeAppleAuthSession() -> URLSession {
        // Register globally before any anisette provisioning can run
        // (see above); idempotent, and also called from init/signIn.
        LunaAppleAuthHeaderProtocol.registerGloballyOnce()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LunaAppleAuthHeaderProtocol.self]
        // Session-level headers are only a backstop: a request that
        // sets its own value wins over these, which is exactly how
        // the raw "<macOS;" client-info used to slip through. The
        // protocol above is authoritative because it rewrites the
        // request itself.
        configuration.httpAdditionalHeaders = [
            "X-Apple-Client-App-Name": "Xcode",
            "X-Apple-I-Client-Bundle-Id": "com.apple.dt.Xcode",
            "X-Apple-App-Info": "com.apple.gs.xcode.auth",
            "X-Xcode-Version": "26.0"
        ]
        return URLSession(configuration: configuration)
    }
    private let anisetteManager = AnisetteDataManager()
    private var verificationContinuation: CheckedContinuation<TwoFactorResponse, Error>?
    /// Set once Apple has asked for a two-factor code during the current
    /// attempt. Automatic retries must not re-submit credentials after that
    /// point, or Apple may send duplicate codes / lock the sign-in.
    private var verificationWasRequested = false
    private var verificationCodeSubmitted = false
    @Published private(set) var lastCodeResendDate: Date?
    @Published private(set) var isResendingCode = false
    private let serverListURL = URL(string: "https://raw.githubusercontent.com/SideStore/anisette-servers/main/servers.json")!

    init() {
        // Before the saved-account auto-renew below can start a
        // sign-in (and with it anisette provisioning on
        // URLSession.shared), make sure the Apple auth header
        // protocol is registered globally as well as per-session.
        LunaAppleAuthHeaderProtocol.registerGloballyOnce()
        // Restore the saved account/session/team as one consistent set.
        // Previously the three Keychain records were applied in sequence,
        // each overwriting the last, so an expired standalone session
        // record could clobber a valid saved account (and its team) and
        // the user was asked to sign in again despite having enabled
        // account saving.
        var restoredSession: AuthSession?
        if let data = Self.keychainData(account: "apple-auth-session"),
           let restored = try? JSONDecoder().decode(AuthSession.self, from: data) {
            restoredSession = restored
        }
        var restoredTeam: Team?
        if let data = Self.keychainData(account: "apple-developer-team"),
           let team = try? JSONDecoder().decode(Team.self, from: data) {
            restoredTeam = team
        }
        if let data = Self.keychainData(account: "apple-developer-accounts"),
           let restored = try? JSONDecoder().decode([SavedAppleDeveloperAccount].self, from: data) {
            savedAccounts = restored
        }
        // Prefer the saved account matching the restored session/team;
        // otherwise the first saved account. Its session and team are
        // restored together, never mixed with another account's.
        let activeAccount = savedAccounts.first(where: {
            $0.appleID.caseInsensitiveCompare(restoredSession?.account.appleID ?? "") == .orderedSame
                && (restoredTeam == nil || $0.team.identifier == restoredTeam?.identifier)
        }) ?? savedAccounts.first
        if let activeAccount {
            authenticatedSession = activeAccount.authSession
            selectedTeam = activeAccount.team
            appleID = activeAccount.appleID
            teams = [activeAccount.team]
        } else if let restoredSession {
            authenticatedSession = restoredSession
            appleID = restoredSession.account.appleID
            if let restoredTeam {
                selectedTeam = restoredTeam
                teams = [restoredTeam]
            }
        }
        // The toggle preference is persisted separately from the
        // password itself. Previously the toggle only took effect
        // at the next sign-in, so turning it on while already
        // signed in saved nothing and the choice (and password)
        // were gone after leaving the app; turning it off likewise
        // left the saved password in the Keychain until a later
        // sign-in happened to delete it.
        let rememberPreference = UserDefaults.standard
            .object(forKey: "luna.apple.rememberPassword") as? Bool
        if let data = Self.keychainData(account: "apple-account-password"),
           let savedPassword = String(data: data, encoding: .utf8), !savedPassword.isEmpty {
            if rememberPreference == false {
                Self.deleteKeychainData(account: "apple-account-password")
            } else {
                password = savedPassword
                rememberPassword = true
            }
        }
        if let rememberPreference {
            rememberPassword = rememberPreference
        }
        if appleID.isEmpty,
           let data = Self.keychainData(account: "apple-account-email"),
           let savedEmail = String(data: data, encoding: .utf8) {
            appleID = savedEmail
        }
        if let data = Self.keychainData(account: "manual-device-udid"),
           let saved = String(data: data, encoding: .utf8),
           let valid = Self.normalizedDeviceUDID(saved) {
            manualDeviceUDID = valid
            manualUDIDStatus = "Manual UDID saved."
        }
        if let authenticatedSession {
            // A stored session token exists: restore it as-is and
            // let Apple be the judge of whether it has expired
            // (restorePersistedSession). The local isValid flag
            // alone used to declare the session expired and demand
            // sign-in again after leaving the app, even when the
            // developer session was still accepted.
            status = "Restored Apple Developer session for \(authenticatedSession.account.appleID). No sign-in needed."
            Task { await restorePersistedSession() }
        } else if rememberPassword, !appleID.isEmpty, !password.isEmpty {
            // No session token stored at all, but saved credentials
            // exist: renew silently instead of asking the user to
            // sign in again. A two-factor code may still be
            // requested by Apple; that UI appears as usual.
            status = "Saved Apple Account found. Renewing the session automatically\u{2026}"
            Task { await signIn() }
        }
        if !savedAccounts.isEmpty {
            Task { await refreshAccountQuotas() }
        }
        refreshSigningExpiryStatus()
    }

    /// Days until the stored certificate/profile stop working, so the
    /// user can refresh before Luna stops opening (free teams: 7 days).
    func refreshSigningExpiryStatus() {
        var expiries: [Date] = []
        if let p12 = Self.keychainData(account: "apple-signing-identity"),
           let keyStore = try? KeyStore(p12Data: p12) {
            expiries.append(keyStore.certificate.expiryDate)
        }
        if let data = Self.keychainData(account: "apple-luna-provisioning-profiles"),
           let profiles = try? JSONDecoder().decode([ProvisioningProfile].self, from: data) {
            expiries.append(contentsOf: profiles.map(\.expirationDate))
        }
        // The profile this install is actually running under (e.g.
        // re-signed externally) counts too, even when Luna
        // has no stored signing identity of its own.
        if let embedded = LunaExpiryShared.embeddedProvisioningProfileExpiry() {
            expiries.append(embedded)
        }
        guard let earliest = expiries.min() else {
            signingExpiryStatus = "No signing certificate or provisioning profile stored yet. Create the signing identity before updating."
            LunaExpiryShared.recordExpiry(nil)
            return
        }
        // Feed the home-screen expiry widget.
        LunaExpiryShared.recordExpiry(earliest)
        let days = Calendar.current.dateComponents([.day], from: Date(), to: earliest).day ?? 0
        if earliest <= Date() {
            signingExpiryStatus = "Signing expired on \(earliest.formatted(date: .abbreviated, time: .omitted)). Renew the signing identity, then tap Refresh App to extend it."
        } else if days <= 2 {
            signingExpiryStatus = "Signing expires in \(max(days, 0)) day(s), on \(earliest.formatted(date: .abbreviated, time: .omitted)). Tap Refresh App now to extend it before Pandora stops opening."
        } else {
            signingExpiryStatus = "Signing valid until \(earliest.formatted(date: .abbreviated, time: .omitted)) (\(days) days left). Tap Refresh App before then to extend it."
        }
        scheduleSigningExpiryReminder(expiry: earliest)
    }

    private func scheduleSigningExpiryReminder(expiry: Date) {
        let center = UNUserNotificationCenter.current()
        let identifier = "luna.signing-expiry-reminder"
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        // Remind a day before expiry (or in an hour if already close).
        let fireDate = max(expiry.addingTimeInterval(-24 * 3600), Date().addingTimeInterval(3600))
        guard expiry > Date() else { return }
        let content = UNMutableNotificationContent()
        content.title = "Pandora signing expires soon"
        content.body = "Open Pandora → Settings → Sideloading and tap Refresh App to extend signing before \(expiry.formatted(date: .abbreviated, time: .omitted)), or Pandora may stop opening."
        content.sound = .default
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        )
        center.add(request)
    }

    /// The anisette device identity Apple last accepted. Since ~20 Dec 2026
    /// Apple refuses most newly provisioned anisette identities at GrandSlam
    /// SRP init with -29004 "possible environment mismatch" (before the
    /// password is checked), and a refused identity is never accepted later.
    /// So the stored identifier/ADI blob are only replaced after a sign-in
    /// succeeds; on -29004 a fresh identity is provisioned and retried.
    private var storedAnisetteIdentifier: UUID? {
        UserDefaults.standard.string(forKey: "luna.apple.anisette.identifier")
            .flatMap(UUID.init(uuidString:))
    }

    private func persistAcceptedAnisetteIdentity(identifier: UUID, adiBlob: Data?) {
        UserDefaults.standard.set(identifier.uuidString, forKey: "luna.apple.anisette.identifier")
        if let adiBlob {
            Self.saveKeychainData(adiBlob, account: "anisette-adi-blob")
        }
    }

    /// Persists the session token, account email and selected team
    /// to the Keychain as one set, plus the saved-accounts record
    /// when a team is selected. This must run on every path that
    /// establishes or changes the session: previously the team was
    /// only written inside the saved-accounts record (and only on
    /// some sign-in paths), so if that record was missing or failed
    /// to decode, a relaunch restored a session with no team and
    /// no team list, which looked exactly like being signed out.
    @discardableResult
    private func persistSessionToKeychain() -> Bool {
        guard let authenticatedSession else { return false }
        var succeeded = true
        if let data = try? JSONEncoder().encode(authenticatedSession) {
            succeeded = Self.saveKeychainData(data, account: "apple-auth-session") && succeeded
        } else {
            succeeded = false
        }
        succeeded = Self.saveKeychainData(
            Data(authenticatedSession.account.appleID.utf8),
            account: "apple-account-email"
        ) && succeeded
        if let selectedTeam {
            if let data = try? JSONEncoder().encode(selectedTeam) {
                succeeded = Self.saveKeychainData(data, account: "apple-developer-team") && succeeded
            } else {
                succeeded = false
            }
            persistActiveAccount()
        }
        return succeeded
    }

    /// Applies the "Remember password securely for renewal" toggle
    /// immediately, instead of only at the next sign-in. Session
    /// tokens are persisted independently of this toggle; only the
    /// password is gated by it.
    func setRememberPassword(_ remember: Bool) {
        rememberPassword = remember
        UserDefaults.standard.set(remember, forKey: "luna.apple.rememberPassword")
        if remember {
            if !password.isEmpty {
                Self.saveKeychainData(Data(password.utf8), account: "apple-account-password")
            }
            if !appleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Self.saveKeychainData(Data(appleID.utf8), account: "apple-account-email")
            }
            // With an empty password field (already signed in) the
            // stored preference applies at the next sign-in; the
            // session token itself is already in the Keychain.
        } else {
            Self.deleteKeychainData(account: "apple-account-password")
        }
    }

    /// True only for an Apple auth/session rejection (expired or
    /// revoked session), as opposed to a transient network/server
    /// failure. Only this may demand a fresh sign-in.
    static func isAppleSessionExpiredError(_ error: Error) -> Bool {
        let text = error.localizedDescription.lowercased()
        return text.contains("1100")
            || text.contains("session has expired")
            || text.contains("session expired")
            || text.contains("invalid session")
            || text.contains("unauthorized")
            || text.contains("not authorized")
    }

    /// Restores and validates the persisted Apple session on
    /// launch and on returning to the foreground (throttled to
    /// once an hour while a team is selected). The session is
    /// kept unless Apple itself rejects it as expired/revoked;
    /// then it is renewed silently when password saving is on, or
    /// the user is asked to sign in. Transient failures keep the
    /// restored session untouched.
    func restorePersistedSession() async {
        guard !isSigningIn, !isRestoringSession else { return }
        if authenticatedSession == nil,
           let data = Self.keychainData(account: "apple-auth-session"),
           let restored = try? JSONDecoder().decode(AuthSession.self, from: data) {
            authenticatedSession = restored
            appleID = restored.account.appleID
            if selectedTeam == nil,
               let teamData = Self.keychainData(account: "apple-developer-team"),
               let team = try? JSONDecoder().decode(Team.self, from: teamData) {
                selectedTeam = team
                teams = [team]
            }
        }
        guard let session = authenticatedSession else { return }
        if selectedTeam != nil, let lastSessionValidationDate,
           Date().timeIntervalSince(lastSessionValidationDate) < 3600 {
            return
        }
        isRestoringSession = true
        defer { isRestoringSession = false }
        do {
            let availableTeams = try await portal.fetchTeams(
                for: session.account, session: session.session
            )
            guard !availableTeams.isEmpty else {
                throw NSError(domain: "LunaAppleAccount", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Apple did not return a developer team for this account."])
            }
            teams = availableTeams
            if let selectedTeam,
               let refreshed = availableTeams.first(where: { $0.identifier == selectedTeam.identifier }) {
                self.selectedTeam = refreshed
            } else if availableTeams.count == 1 {
                selectedTeam = availableTeams[0]
            } else {
                // Session is valid; the user still has to pick a
                // team. That is not a sign-in failure.
                selectedTeam = nil
            }
            lastSessionValidationDate = Date()
            persistSessionToKeychain()
            status = selectedTeam == nil
                ? "Apple Account session restored. Select your developer team to continue."
                : "Restored Apple Developer session for \(session.account.appleID). No sign-in needed."
        } catch {
            guard Self.isAppleSessionExpiredError(error) else {
                // Network/server trouble says nothing about the
                // session: keep it and do not demand sign-in.
                return
            }
            authenticatedSession = nil
            lastSessionValidationDate = nil
            Self.deleteKeychainData(account: "apple-auth-session")
            appleID = session.account.appleID
            if rememberPassword, !password.isEmpty {
                status = "Saved Apple session expired. Renewing it automatically\u{2026}"
                await signIn()
            } else {
                status = "Saved Apple Developer session expired. Sign in again to renew it."
            }
        }
    }

    func signIn() async {
        guard !isSigningIn else { return }
        let email = appleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let emailParts = email.split(separator: "@")
        guard emailParts.count == 2, emailParts[1].contains("."),
              !email.contains(where: \.isWhitespace), !password.isEmpty else {
            status = "Enter your Apple Account email and password."
            return
        }
        isSigningIn = true
        defer { isSigningIn = false }
        // Belt and braces: registration must precede anisette
        // provisioning on URLSession.shared (see makeAppleAuthSession).
        LunaAppleAuthHeaderProtocol.registerGloballyOnce()
        // Apple (via SideSign's GSA client) and the anisette providers
        // occasionally answer with an HTML 5xx page instead of the expected
        // plist. That is transient: retry a bounded number of times with
        // backoff, and never surface the raw HTML to the user. Retrying stops
        // once a two-factor code has been requested (see
        // verificationWasRequested) so credentials are not re-submitted
        // mid-verification, and the in-flight code/resend flow keeps the
        // identity it was issued to.
        // -29004 identity refusals are common (other sideloaders report
        // roughly eleven in twelve new identities refused), so allow many
        // fresh-identity attempts for those. A 503 is different: it is
        // Apple's edge refusing the request shape/identity before the
        // password is checked, so retrying the SAME identity twenty
        // times (the old behaviour) just repeats the same refusal and
        // risks rate-limiting. Below, a 503 gets one same-identity
        // retry (in case it really is transient), then at most three
        // fresh identities, then it stops. Rotating here only changes
        // the in-memory identity: the stored accepted identity/account
        // are untouched unless a later attempt actually succeeds (or
        // reaches 2FA), at which point the new identity is persisted.
        // A typical success takes well under a minute.
        let maxAttempts = 20
        let maxApple503Refusals = 5 // 1 same-identity + 3 fresh + final
        let maxTransientServerRefusals = 5
        // An empty 200 from MidService provisioning is already
        // retried across every anisette server inside one
        // fetchAnisetteDataWithFailover call (each server runs a
        // whole fresh lookup/start/cpim/finish exchange), so the
        // sign-in loop must not then loop over all servers again
        // and again: at most three sign-in attempts for this
        // class, with backoff, then stop. Never after 2FA.
        let maxEmptyProvisioningRefusals = 3
        // -20970 at SRP init is a pre-password identity gate
        // (missing client-app identity, or the serial Apple
        // banned on 2027-01-01). The serial/identity shape is
        // fixed in the interceptor, but a stored identity
        // provisioned under the banned serial may still be
        // refused: allow at most three fresh identities for
        // this class, never after 2FA, then stop with the short
        // message instead of looping to maxAttempts.
        let max20970Refusals = 3
        var refusals20970 = 0
        var attempt = 0
        var identityIdentifier = storedAnisetteIdentifier ?? UUID()
        var identityAdiBlob = storedAnisetteIdentifier == nil
            ? nil : Self.keychainData(account: "anisette-adi-blob")
        var identityWasRefused = false
        var apple503Refusals = 0
        var transientServerRefusals = 0
        var emptyProvisioningRefusals = 0
        while true {
            attempt += 1
            verificationWasRequested = false
            do {
                status = attempt == 1
                    ? "Preparing Apple device authentication…"
                    : (identityWasRefused
                        ? "Apple refused that device identity (not your password). Trying a new one (attempt \(attempt) of \(maxAttempts))…"
                        : "Retrying Apple sign-in (attempt \(attempt) of \(maxAttempts))…")
                // Anisette providers receive device-authentication data only.
                // Apple Account credentials are sent directly to Apple's GSA endpoint.
                let serverList = try await anisetteManager.fetchServerList(from: serverListURL)
                // The server list is fetched from an unpinned upstream branch, so
                // do not trust it blindly: only well-formed HTTPS endpoints, in
                // list order, without duplicates.
                var seenServerAddresses = Set<String>()
                let servers = serverList.servers.compactMap { entry -> URL? in
                    guard let url = URL(string: entry.address),
                          url.scheme?.lowercased() == "https",
                          url.host != nil,
                          seenServerAddresses.insert(url.absoluteString).inserted
                    else { return nil }
                    return url
                }
                guard !servers.isEmpty else { throw AnisetteError.noServersConfigured }
                // Rotate the starting server per attempt so repeated
                // identity provisioning is spread across providers.
                let rotation = (attempt - 1) % servers.count
                let orderedServers = Array(servers[rotation...]) + Array(servers[..<rotation])
                // Supply the serial fallback BEFORE ADI provisioning.
                // Normalising AnisetteData after fetch is too late: the
                // anisette provider uses these headers during GrandSlam
                // lookup/provisioning when it creates a fresh identity.
                let provisioningHeaders = AnisetteRequestHeaders().with {
                    $0.serialNumber = "C02000010000"
                }
                let result = try await anisetteManager.fetchAnisetteDataWithFailover(
                    servers: orderedServers,
                    identifier: identityIdentifier,
                    existingAdiBlob: identityAdiBlob,
                    headers: provisioningHeaders
                )
                // Normalise the identity itself, not just the wire
                // headers: SideSign reuses anisetteData.clientInfo
                // verbatim for 2FA verify/resend and developer-portal
                // requests, and persists it in the saved session, so
                // a raw "<macOS;" / Xcode-token client-info or "0"
                // serial would otherwise keep presenting the identity
                // Apple's edge 503s on every later stage. The header
                // protocol remains as the safety net for requests
                // Luna does not construct (anisette provisioning).
                var anisetteData = result.data
                anisetteData.clientInfo = LunaAppleAuthHeaderProtocol
                    .normalizedClientInfo(anisetteData.clientInfo)
                let serial = anisetteData.serialNumber
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                // C02000000000 (the previous fallback, and what a
                // stored identity may still carry) is rejected by
                // Apple with -20970 since 2027-01-01 regardless of
                // account; the current known-good serial is
                // C02000010000 (SideInstaller/iLoader). Rewrite it
                // here as well as in provisioning headers and the
                // wire interceptor, so provisioning and SRP always
                // present the same, unbanned serial.
                if serial.isEmpty || serial == "0" || serial == "C02000000000" {
                    anisetteData.serialNumber = "C02000010000"
                }
                status = "Signing in to Apple…"
                let authenticated = try await portal.authenticate(
                    appleID: email,
                    password: password,
                    anisetteData: anisetteData,
                    xcodeVersion: "26.0",
                    verificationHandler: { [weak self] request in
                        guard let self else { return .cancel }
                        // Apple accepted this identity and password far
                        // enough to send a code: persist the identity now.
                        // Otherwise a failed code entry discards it, the
                        // next sign-in provisions a different identity,
                        // Apple sends a new code, and the code the user
                        // pastes (from the previous attempt) is 'wrong'.
                        await self.persistAcceptedAnisetteIdentity(
                            identifier: identityIdentifier,
                            adiBlob: result.newAdiBlob ?? identityAdiBlob
                        )
                        return try await self.awaitVerification(request)
                    }
                )
                // Apple accepted this identity: keep it for future sign-ins.
                persistAcceptedAnisetteIdentity(
                    identifier: identityIdentifier,
                    adiBlob: result.newAdiBlob ?? identityAdiBlob
                )
                let availableTeams = try await portal.fetchTeams(for: authenticated.account, session: authenticated.session)
                guard !availableTeams.isEmpty else {
                    throw NSError(domain: "LunaAppleAccount", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Apple did not return a developer team for this account."])
                }
                authenticatedSession = authenticated
                teams = availableTeams
                if availableTeams.count == 1 {
                    selectedTeam = availableTeams[0]
                } else if !availableTeams.contains(where: { $0.identifier == selectedTeam?.identifier }) {
                    selectedTeam = nil
                }
                lastSessionValidationDate = Date()
                // Always persist the session (and team, when one is
                // selected), even when the user still has to pick a
                // team: leaving the app at that point used to lose
                // the sign-in entirely.
                var keychainSaveFailed = !persistSessionToKeychain()
                UserDefaults.standard.set(rememberPassword, forKey: "luna.apple.rememberPassword")
                var passwordSaveFailed = false
                if rememberPassword {
                    passwordSaveFailed = !Self.saveKeychainData(Data(password.utf8), account: "apple-account-password")
                } else {
                    Self.deleteKeychainData(account: "apple-account-password")
                    password = ""
                }
                status = (passwordSaveFailed || keychainSaveFailed)
                    ? "Apple Account authenticated, but some sign-in data could not be saved to the Keychain, so you may need to sign in again next time."
                    : (availableTeams.count == 1
                        ? "Apple Account authenticated. Developer team selected."
                        : "Apple Account authenticated. Select your developer team to continue.")
                if availableTeams.count == 1 {
                    Task { await refreshAccountQuotas() }
                }
                return
            } catch {
                let environmentMismatch = Self.isEnvironmentMismatchError(error)
                // 503 from Apple's edge (provisioning lookup/SPIM/PTM
                // or SRP init) is an identity/request-shape refusal,
                // like -29004/-20970, not a password failure. Treat it
                // the same way, but tightly bounded: first refusal
                // retries the same identity once after backoff (below),
                // refusals 2...4 provision a fresh identity, and the
                // fifth stops instead of looping to maxAttempts.
                let apple503 = Self.isApple503Error(error)
                if apple503 { apple503Refusals += 1 }
                let freshIdentityFor503 = apple503
                    && apple503Refusals > 1
                    && apple503Refusals < maxApple503Refusals
                let emptyProvisioning = Self.isEmptyProvisioningError(error)
                if emptyProvisioning { emptyProvisioningRefusals += 1 }
                let refusal20970 = Self.is20970Error(error)
                if refusal20970 { refusals20970 += 1 }
                let transientServerError = !environmentMismatch
                    && !apple503
                    && !emptyProvisioning
                    && !refusal20970
                    && Self.isRetryableAppleServerError(error)
                if transientServerError { transientServerRefusals += 1 }
                let retryable = (environmentMismatch
                        || (refusal20970 && refusals20970 < max20970Refusals)
                        || freshIdentityFor503
                        || (apple503 && apple503Refusals < maxApple503Refusals)
                        || (emptyProvisioning
                            && emptyProvisioningRefusals < maxEmptyProvisioningRefusals)
                        || (transientServerError
                            && transientServerRefusals < maxTransientServerRefusals))
                    && !verificationWasRequested
                    && attempt < maxAttempts
                    && !Task.isCancelled
                guard retryable else {
                    status = Self.userFacingAppleMessage(for: error)
                    return
                }
                if emptyProvisioning {
                    // Whole-exchange retry only: the next attempt
                    // re-runs lookup/start/cpim/finish from scratch
                    // (a cpim is bound to its spim session and is
                    // never replayed). First retry keeps the same
                    // identity; if Apple answers empty again, the
                    // final attempt provisions a fresh identity in
                    // case the half-provisioned device-id state is
                    // what Apple is refusing. Stored accepted
                    // identity/account stay untouched unless an
                    // attempt succeeds or reaches 2FA.
                    if emptyProvisioningRefusals >= 2 {
                        identityWasRefused = true
                        identityIdentifier = UUID()
                        identityAdiBlob = nil
                    } else {
                        identityWasRefused = false
                    }
                    let delaySeconds: UInt64 = emptyProvisioningRefusals == 1 ? 3 : 8
                    status = "Apple returned an empty response while preparing device authentication. Retrying in \(delaySeconds) seconds…"
                    do {
                        try await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
                    } catch {
                        status = Self.userFacingAppleMessage(for: error)
                        return
                    }
                    continue
                }
                if environmentMismatch || freshIdentityFor503 || refusal20970 {
                    // A refused identity will never be accepted: provision
                    // a brand-new one (new identifier, no ADI blob) instead
                    // of retrying the same stored identity forever. Only
                    // the in-memory identity changes; the saved account
                    // and stored accepted identity stay as they were
                    // unless this new identity succeeds or reaches 2FA.
                    identityWasRefused = true
                    identityIdentifier = UUID()
                    identityAdiBlob = nil
                    continue
                }
                identityWasRefused = false
                // Transient server failure: brief bounded backoff.
                let delaySeconds: UInt64 = attempt == 1 ? 2 : 5
                let failureMessage = Self.userFacingAppleMessage(for: error)
                status = failureMessage + " Retrying in \(delaySeconds) seconds…"
                do {
                    try await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
                } catch {
                    status = failureMessage
                    return
                }
            }
        }
    }

    /// GrandSlam -29004 "possible environment mismatch": Apple refused the
    /// provisioned anisette device identity at SRP init, before checking
    /// the password. Only a fresh identity can succeed.
    static func isEnvironmentMismatchError(_ error: Error) -> Bool {
        // -29004 environment mismatch, -22410 'action could not be
        // completed' and -45061 'not provisioned for this server' are all
        // Apple refusing the provisioned anisette device identity (stale
        // ADI blob, or device-id string/case differing from provisioning),
        // not the password or code. Only a fresh identity can succeed, and
        // only before a verification code has been requested: after that
        // the code is bound to this session/identity, so rotating would
        // invalidate the code the user is about to enter.
        let text = error.localizedDescription.lowercased()
        return text.contains("29004") || text.contains("22410")
            || text.contains("45061")
            || text.contains("environment mismatch")
            || text.contains("environmental mismatch")
            || text.contains("not provisioned for this server")
    }

    /// GrandSlam -20970 at SRP init: Apple refused the request
    /// identity before checking the password (client-app
    /// identity gate since 2026-12-25; banned serial since
    /// 2027-01-01). Not a wrong-password error.
    static func is20970Error(_ error: Error) -> Bool {
        error.localizedDescription.lowercased().contains("20970")
    }

    /// True for an HTTP 503 refusal from Apple's auth edge. This is
    /// the status AnisetteKit surfaces for provisioning
    /// ("Apple lookup/SPIM/PTM endpoint returned HTTP 503") and the
    /// status in the HTML page SideSign surfaces for SRP init, both
    /// before the password is checked. Detection is text-based
    /// because neither library exposes the HTTP status across its
    /// API boundary; the boundary check in
    /// appleServerErrorStatusCode keeps unrelated numbers containing
    /// "503" from matching. No credential or header value is logged
    /// or inspected here, only the error's own description.
    static func isApple503Error(_ error: Error) -> Bool {
        appleServerErrorStatusCode(in: error.localizedDescription.lowercased()) == 503
    }

    /// True for transient Apple/anisette server failures worth one more
    /// attempt: an HTML or otherwise unparseable (non-plist) response, any
    /// 5xx status embedded in the error text, or a transient URL loading
    /// failure. SideSign surfaces the GSA response body inside its error
    /// description, so detection is necessarily text-based here; the HTTP
    /// status itself is not exposed across that API boundary.
    static func isRetryableAppleServerError(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .networkConnectionLost, .cannotConnectToHost,
                 .dnsLookupFailed, .notConnectedToInternet:
                return true
            default:
                break
            }
        }
        let text = error.localizedDescription.lowercased()
        if text.contains("<html") || text.contains("<!doctype")
            || text.contains("unparseable")
            || text.contains("invalid server response")
            || Self.isUnparseableFormatText(text) {
            return true
        }
        return appleServerErrorStatusCode(in: text) != nil
    }

    /// True for the typed empty-provisioning failure the header
    /// protocol raises when Apple answers a MidService
    /// start/finish (or lookup) POST with HTTP 200 and a
    /// zero-byte body (2027-01-02 log: finishMachineProvisioning
    /// httpStatus=200 bodyBytes=0, lookup then succeeding).
    /// Without the typed error AnisetteKit's plist parse escapes
    /// as raw NSCocoaError 3840 and the sign-in loop treated it
    /// as a generic transient, re-running every anisette server
    /// up to five times. This class gets its own tight budget
    /// in signIn (see maxEmptyProvisioningRefusals).
    static func isEmptyProvisioningError(_ error: Error) -> Bool {
        let nsError = error as NSError
        // 2001: Apple empty 200. 2002: local body-reconstruction
        // failure, which must also retry as a whole exchange
        // rather than forwarding an empty POST.
        if nsError.domain == "LunaAppleAuth",
           nsError.code == 2001 || nsError.code == 2002 {
            return true
        }
        let text = error.localizedDescription.lowercased()
        return text.contains("empty provisioning response")
            || text.contains("request body could not be reconstructed")
    }

    /// NSCocoaErrorDomain 3840 as surfaced raw by AnisetteKit's
    /// provisioning parse (`try PropertyListSerialization…` inside
    /// its fetchPtmTk guard, so a non-plist finishMachineProvisioning
    /// body escapes as Foundation's "The data couldn't be read
    /// because it isn't in the correct format." instead of a typed
    /// AnisetteError). Same class as an HTML/unparseable response:
    /// Apple answered something other than the expected plist
    /// before the password was checked, so it is bounded-retryable
    /// and must never reach the UI verbatim.
    static func isUnparseableFormatText(_ lowercasedText: String) -> Bool {
        lowercasedText.contains("correct format")
            || lowercasedText.contains("3840")
    }

    /// Extracts a 5xx status code mentioned in an error description, if any.
    private static func appleServerErrorStatusCode(in lowercasedText: String) -> Int? {
        for code in [500, 502, 503, 504] {
            // Require a non-digit boundary so unrelated numbers that merely
            // contain the digits (ids, counts) are not mistaken for a status.
            let digits = String(code)
            if lowercasedText.contains(" \(digits)") || lowercasedText.contains("(\(digits)")
                || lowercasedText.contains("\(digits) ") || lowercasedText.contains("\(digits):")
                || lowercasedText.hasPrefix(digits) {
                return code
            }
        }
        return nil
    }

    /// The only form in which an Apple sign-in/signing error may reach the
    /// UI. Raw HTML (or any unparseable server body) is replaced with a
    /// plain explanation; other errors pass through unchanged.
    static func userFacingAppleMessage(for error: Error) -> String {
        userFacingAppleMessage(forRawMessage: error.localizedDescription)
    }

    static func userFacingAppleMessage(forRawMessage rawMessage: String) -> String {
        let text = rawMessage.lowercased()
        let looksLikeHTML = text.contains("<html") || text.contains("<!doctype")
            || text.contains("</") || text.contains("<head") || text.contains("<body")
        let unparseable = text.contains("unparseable")
            || text.contains("invalid server response")
            || isUnparseableFormatText(text)
        if let code = appleServerErrorStatusCode(in: text), looksLikeHTML || unparseable {
            return "Apple rejected the sign-in request before checking your password (\(code)). This is not a wrong-password error. Wait a few minutes and sign in again, using only the newest code Apple sends."
        }
        if text.contains("empty provisioning response")
            || text.contains("request body could not be reconstructed") {
            return "Apple returned an empty response while preparing device authentication. Wait a few minutes and sign in again."
        }
        if looksLikeHTML || unparseable {
            return "Apple returned an unexpected response while preparing device authentication. Wait a few minutes and sign in again."
        }
        if let code = appleServerErrorStatusCode(in: text) {
            return "Apple rejected the sign-in request before checking your password (\(code)). This is not a wrong-password error. Wait a few minutes and sign in again, using only the newest code Apple sends."
        }
        if text.contains("434") {
            return "Apple refused the verification request itself (HTTP 434) — this does not mean the code was wrong. Tap \u{201C}Send a new code\u{201D} and enter only the newest code."
        }
        if text.contains("20970") {
            return "Apple sign-in failed (error -20970). This is not a wrong-password error. Try again on the latest build."
        }
        if text.contains("no current certificates")
            || text.contains("matching the provided certificate") {
            return "Apple no longer has the stored signing certificate on this team (error 35). Tap \u{201C}Create / renew signing certificate and profile\u{201D} to create a new one."
        }
        if text.contains("1100") {
            return "Your saved Apple Developer session has expired (error 1100). Pandora will renew it with your saved account if password saving is on; otherwise sign in again."
        }
        if text.contains("29004") || text.contains("22410") || text.contains("45061")
            || text.contains("environment mismatch")
            || text.contains("environmental mismatch")
            || text.contains("not provisioned for this server") {
            return "Apple refused Pandora's device identity (error 22410/29004) — this is not a wrong password or wrong code. Wait a few minutes, then sign in again and use only the newest code Apple sends."
        }
        return rawMessage
    }


    /// Accepts the two hardware UDID shapes Apple registers:
    /// modern `XXXXXXXX-XXXXXXXXXXXXXXXX` (8-16 hex) and legacy
    /// 40-hex. Tolerates pasted surrounding text/spaces by extracting
    /// the matching token; returns nil for anything else.
    static func normalizedDeviceUDID(_ raw: String) -> String? {
        let compact = raw.uppercased().filter { !$0.isWhitespace }
        func isHex(_ s: Substring) -> Bool { !s.isEmpty && s.allSatisfy(\.isHexDigit) }
        // Scan for an 8-16 hex token anywhere in the pasted text.
        let chars = Array(compact)
        if chars.count >= 25 {
            for start in 0...(chars.count - 25) {
                let token = chars[start..<(start + 25)]
                if token[token.startIndex + 8] == "-",
                   isHex(Substring(String(token.prefix(8)))),
                   isHex(Substring(String(token.suffix(16)))) {
                    return String(token)
                }
            }
        }
        let hexOnly = compact.filter(\.isHexDigit)
        if hexOnly.count == 40, compact.allSatisfy({ $0.isHexDigit }) {
            return hexOnly
        }
        return nil
    }

    /// UDID to register/sign for: one read through pairing wins,
    /// otherwise the manually pasted one (pairing not required).
    func effectiveDeviceUDID(connectionUDID: String?) -> String {
        if let connectionUDID, !connectionUDID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return connectionUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let manual = Self.normalizedDeviceUDID(manualDeviceUDID) {
            return manual
        }
        // The embedded provisioning profile names this device.
        // Without this, Refresh App fell back to a stored identity
        // that may not exist (install signed externally) and
        // stopped with a generic identity error even though
        // signing was valid and the connection worked.
        if let embedded = LunaExpiryShared.embeddedProvisioningProfileInfo()?.provisionedDevices.first,
           let normalized = Self.normalizedDeviceUDID(embedded) {
            return normalized
        }
        return ""
    }

    func saveManualDeviceUDID() {
        guard let valid = Self.normalizedDeviceUDID(manualDeviceUDID) else {
            manualUDIDStatus = "That does not look like an iPhone UDID. Paste the full UDID (for example 00008110-XXXXXXXXXXXXXXXX, or a 40-character hex UDID on older devices)."
            return
        }
        manualDeviceUDID = valid
        manualUDIDStatus = Self.saveKeychainData(Data(valid.utf8), account: "manual-device-udid")
            ? "Manual UDID saved."
            : "Manual UDID is valid but could not be saved to the Keychain; it will be used for this session only."
    }

    func clearManualDeviceUDID() {
        manualDeviceUDID = ""
        Self.deleteKeychainData(account: "manual-device-udid")
        manualUDIDStatus = "Manual UDID removed."
    }

    /// Apple error 35: "There are no current certificates on this
    /// team matching the provided certificate IDs compatible with
    /// IOS_APP_DEVELOPMENT profiles." The stored certificate was
    /// revoked/expired on Apple's side, or belongs to another
    /// team/account than the one now selected, so profile creation
    /// can never succeed with it. Detection is text-based because
    /// SideSign surfaces the developer-portal response in its
    /// error description without a typed code.
    static func isStaleCertificateError(_ error: Error) -> Bool {
        let text = error.localizedDescription.lowercased()
        if text.contains("no current certificates")
            || text.contains("matching the provided certificate") {
            return true
        }
        return text.contains("certificate")
            && (text.contains("(35)") || text.contains("error 35")
                || (error as NSError).code == 35)
    }

    /// Drops the stored signing certificate and the provisioning
    /// profiles issued for it, so the next attempt creates a fresh
    /// certificate through the normal create/renew flow instead of
    /// reusing one Apple no longer has on this team.
    private func clearStoredSigningIdentity() {
        Self.deleteKeychainData(account: "apple-signing-identity")
        Self.deleteKeychainData(account: "apple-signing-identity-team")
        Self.deleteKeychainData(account: "apple-luna-provisioning-profiles")
    }

    /// - Parameter forceNewProvisioningProfiles: create fresh profiles
    ///   instead of reusing still-valid ones. Reinstalling under the
    ///   same profile does not move its expiry, so Refresh App (and an
    ///   update meant to extend signing) must force new profiles; the
    ///   certificate and App IDs are still reused unless Apple reports
    ///   error 35, which triggers one clear-and-recreate recovery.
    @discardableResult
    func createOrRenewSigningIdentity(
        deviceUDID: String,
        forceNewProvisioningProfiles: Bool = false,
        isStaleCertificateRecovery: Bool = false
    ) async -> Bool {
        guard self.authenticatedSession != nil, self.selectedTeam != nil else {
            signingStatus = "Sign in and select a developer team first."
            return false
        }
        // Fall back to the manually pasted UDID so signing/device
        // registration works even when pairing has not succeeded.
        let udid = effectiveDeviceUDID(connectionUDID: deviceUDID)
        guard !udid.isEmpty else {
            signingStatus = "No device UDID yet. Paste your iPhone UDID in Pairing and connection below, or pair/connect the device so Pandora can read it, then create the provisioning profile."
            return false
        }
        signingStatus = "Preparing this iPhone for Apple Developer signing…"
        do {
            let appBundleID = Bundle.main.bundleIdentifier ?? "app.luna.player"
            let installedBundle = AppBundle(fileURL: Bundle.main.bundleURL)
            let extensionBundleIDs = installedBundle?.appExtensions.map(\.bundleIdentifier) ?? []
            try await activateBestAccount(for: [appBundleID] + extensionBundleIDs)
            guard let authenticatedSession = self.authenticatedSession,
                  let selectedTeam = self.selectedTeam else {
                throw NSError(domain: "LunaAppleAccount", code: 31,
                              userInfo: [NSLocalizedDescriptionKey: "No usable Apple Account is selected."])
            }
            let session = authenticatedSession.session
            let portal = self.portal

            let registeredDevices = try await portal.fetchDevices(for: selectedTeam, types: .iPhone, session: session)
            let device: Device
            if let registered = registeredDevices.first(where: { $0.identifier.caseInsensitiveCompare(udid) == .orderedSame }) {
                device = registered
            } else {
                device = try await portal.registerDevice(
                    name: UIDevice.current.name,
                    identifier: udid,
                    type: .iPhone,
                    team: selectedTeam,
                    session: session
                )
            }

            let appIDs = try await portal.fetchAppIDs(for: selectedTeam, session: session)
            let appID: AppID
            if let registered = appIDs.first(where: { $0.bundleIdentifier == appBundleID && ($0.expirationDate.map { $0 > Date() } ?? true) }) {
                appID = registered
            } else {
                appID = try await portal.addAppID(
                    withName: "Pandora",
                    bundleIdentifier: appBundleID,
                    team: selectedTeam,
                    session: session
                )
            }

            // Reuse the stored certificate only while it is
            // unexpired AND known to belong to the selected team.
            // A certificate created under another team/account is
            // exactly what Apple rejects with error 35 at profile
            // creation; local expiry alone never proved the
            // certificate still exists on this team. Legacy records
            // without a team tag are still tried once, with the
            // error-35 recovery below as the safety net.
            let storedCertificateTeamID = Self.keychainData(account: "apple-signing-identity-team")
                .flatMap { String(data: $0, encoding: .utf8) }
            let keyStore: KeyStore
            if let storedP12 = Self.keychainData(account: "apple-signing-identity"),
               storedCertificateTeamID == nil
                || storedCertificateTeamID == selectedTeam.identifier,
               let imported = try? KeyStore(p12Data: storedP12),
               imported.certificate.expiryDate > Date() {
                keyStore = imported
            } else {
                let created = try await portal.addCertificate(
                    machineName: "Pandora-\(UIDevice.current.name)",
                    type: .development,
                    to: selectedTeam,
                    session: session
                )
                keyStore = created
                Self.saveKeychainData(try created.exportP12(), account: "apple-signing-identity")
                Self.saveKeychainData(Data(selectedTeam.identifier.utf8),
                                      account: "apple-signing-identity-team")
            }

            let certificateID = keyStore.certificate.identifier ?? keyStore.certificate.serialNumber
            let deviceID = device.deviceID ?? device.identifier
            let profile: ProvisioningProfile
            if !forceNewProvisioningProfiles,
               let existing = try? await portal.downloadProvisioningProfile(
                for: appID,
                isTeamProfile: false,
                subPlatform: nil,
                deviceType: .iPhone,
                team: selectedTeam,
                session: session
            ), existing.expirationDate > Date(), existing.certificates.contains(where: {
                $0.serialNumber.caseInsensitiveCompare(keyStore.certificate.serialNumber) == .orderedSame
            }) {
                profile = existing
            } else {
                profile = try await portal.createProvisioningProfile(
                    // Unique name when forcing: Apple rejects creating a
                    // second profile with an existing profile's name.
                    name: forceNewProvisioningProfiles
                        ? "Pandora iOS Development \(Int(Date().timeIntervalSince1970))"
                        : "Pandora iOS Development",
                    appID: appID,
                    certificateIDs: [certificateID],
                    deviceIDs: [deviceID],
                    team: selectedTeam,
                    session: session
                )
            }
            var profiles = [profile]
            if let installedBundle = AppBundle(fileURL: Bundle.main.bundleURL) {
                for appExtension in installedBundle.appExtensions {
                    let extensionAppID: AppID
                    if let registered = appIDs.first(where: { $0.bundleIdentifier == appExtension.bundleIdentifier && ($0.expirationDate.map { $0 > Date() } ?? true) }) {
                        extensionAppID = registered
                    } else {
                        extensionAppID = try await portal.addAppID(
                            withName: "Pandora Extension",
                            bundleIdentifier: appExtension.bundleIdentifier,
                            team: selectedTeam,
                            session: session
                        )
                    }
                    let extensionProfile: ProvisioningProfile
                    if !forceNewProvisioningProfiles,
                       let existing = try? await portal.downloadProvisioningProfile(
                        for: extensionAppID,
                        isTeamProfile: false,
                        subPlatform: nil,
                        deviceType: .iPhone,
                        team: selectedTeam,
                        session: session
                    ), existing.expirationDate > Date(), existing.certificates.contains(where: {
                        $0.serialNumber.caseInsensitiveCompare(keyStore.certificate.serialNumber) == .orderedSame
                    }) {
                        extensionProfile = existing
                    } else {
                        extensionProfile = try await portal.createProvisioningProfile(
                            name: forceNewProvisioningProfiles
                                ? "Pandora Extension Development \(Int(Date().timeIntervalSince1970))"
                                : "Pandora Extension Development",
                            appID: extensionAppID,
                            certificateIDs: [certificateID],
                            deviceIDs: [deviceID],
                            team: selectedTeam,
                            session: session
                        )
                    }
                    profiles.append(extensionProfile)
                }
            }
            Self.saveKeychainData(try JSONEncoder().encode(profiles), account: "apple-luna-provisioning-profiles")
            Self.saveKeychainData(Data(selectedTeam.identifier.utf8),
                                  account: "apple-signing-identity-team")
            persistActiveAccount()
            await refreshAccountQuotas()
            signingStatus = "Signing identity ready for \(profiles.count) app bundle(s). Certificate expires \(keyStore.certificate.expiryDate.formatted(date: .abbreviated, time: .omitted))."
            refreshSigningExpiryStatus()
            return true
        } catch {
            // Error 35 recovery, shared by Update, Refresh App, the
            // manual create/renew button and IPA import (all funnel
            // through here): clear the stale certificate/profiles,
            // create a new certificate via the normal flow above,
            // then retry profile creation once. The caller then
            // continues to sign + install as usual instead of
            // dead-ending on Apple's raw message.
            if !isStaleCertificateRecovery, Self.isStaleCertificateError(error) {
                clearStoredSigningIdentity()
                signingStatus = "Apple no longer has the stored signing certificate on this team. Creating a new certificate and profile\u{2026}"
                return await createOrRenewSigningIdentity(
                    deviceUDID: deviceUDID,
                    forceNewProvisioningProfiles: true,
                    isStaleCertificateRecovery: true
                )
            }
            signingStatus = Self.isStaleCertificateError(error)
                ? "Signing certificate renewal failed: Apple still reports no matching current certificate on this team (error 35)."
                : Self.userFacingAppleMessage(for: error)
            return false
        }
    }


    /// Signs with the stored identity, or throws naming the exact
    /// missing piece. Returning nil here used to surface as the
    /// generic "A valid Apple signing identity is required" even
    /// when signing was valid and only one piece was absent.
    func signedIPAIfConfigured(data: Data) async throws -> Data {
        guard authenticatedSession != nil, let selectedTeam else {
            throw NSError(domain: "LunaAppleSigning", code: 30,
                          userInfo: [NSLocalizedDescriptionKey: "Sign in to your Apple Account and select your team above, then try again."])
        }
        guard let p12Data = Self.keychainData(account: "apple-signing-identity") else {
            throw NSError(domain: "LunaAppleSigning", code: 31,
                          userInfo: [NSLocalizedDescriptionKey: "Pandora has no stored signing certificate yet. Tap \"Create / renew signing certificate and profile\" above, then try again."])
        }
        guard let profilesData = Self.keychainData(account: "apple-luna-provisioning-profiles"),
              let profiles = try? JSONDecoder().decode([ProvisioningProfile].self, from: profilesData),
              !profiles.isEmpty else {
            throw NSError(domain: "LunaAppleSigning", code: 32,
                          userInfo: [NSLocalizedDescriptionKey: "Pandora has no stored provisioning profiles yet. Tap \"Create / renew signing certificate and profile\" above, then try again."])
        }
        let keyStore = try KeyStore(p12Data: p12Data)
        guard keyStore.certificate.expiryDate > Date(),
              profiles.allSatisfy({ $0.expirationDate > Date() }) else {
            throw NSError(domain: "LunaAppleSigning", code: 33,
                          userInfo: [NSLocalizedDescriptionKey: "The signing certificate or a provisioning profile has expired. Tap \"Create / renew signing certificate and profile\" above, then try again."])
        }

        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("Pandora-Sign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let sourceURL = workspace.appendingPathComponent("source.ipa")
        let outputURL = workspace.appendingPathComponent("Luna-signed.ipa")
        let extractionRoot = workspace.appendingPathComponent("Extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractionRoot, withIntermediateDirectories: true)
        try data.write(to: sourceURL, options: .atomic)

        guard let archive = ZIPFoundation.Archive(url: sourceURL, accessMode: .read) else {
            throw NSError(domain: "LunaAppleSigning", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "The selected IPA is not a readable ZIP archive."])
        }
        for entry in archive {
            // Zip-slip guard: a crafted IPA must not write outside the
            // extraction folder via "../" or absolute entry paths.
            let destination = extractionRoot.appendingPathComponent(entry.path).standardizedFileURL
            guard destination.path.hasPrefix(extractionRoot.standardizedFileURL.path + "/") else {
                throw NSError(domain: "LunaAppleSigning", code: 16,
                              userInfo: [NSLocalizedDescriptionKey: "The IPA contains an unsafe file path and was refused."])
            }
            try archive.extract(entry, to: destination)
        }

        let payload = extractionRoot.appendingPathComponent("Payload", isDirectory: true)
        let appURLs = try FileManager.default.contentsOfDirectory(
            at: payload,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).filter { $0.pathExtension == "app" }
        guard appURLs.count == 1, let appURL = appURLs.first,
              let appBundle = AppBundle(fileURL: appURL) else {
            throw NSError(domain: "LunaAppleSigning", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: "The IPA must contain exactly one readable app bundle in Payload/."])
        }
        guard appBundle.bundleIdentifier == Bundle.main.bundleIdentifier else {
            throw NSError(domain: "LunaAppleSigning", code: 12,
                          userInfo: [NSLocalizedDescriptionKey: "The selected IPA is not Pandora. Refusing to replace another app with Pandora's signing identity."])
        }
        let requiredBundleIDs = Set([appBundle.bundleIdentifier] + appBundle.appExtensions.map(\.bundleIdentifier))
        let availableBundleIDs = Set(profiles.map(\.bundleIdentifier))
        let missing = requiredBundleIDs.subtracting(availableBundleIDs)
        guard missing.isEmpty else {
            throw NSError(domain: "LunaAppleSigning", code: 13,
                          userInfo: [NSLocalizedDescriptionKey: "Missing provisioning profiles for: \(missing.sorted().joined(separator: ", ")). Create the signing identity again."])
        }

        let signer = AppBundleSigner(team: selectedTeam, keyStore: keyStore)
        try await signer.signApp(at: appURL, provisioningProfiles: profiles)

        guard let outputArchive = ZIPFoundation.Archive(url: outputURL, accessMode: .create) else {
            throw NSError(domain: "LunaAppleSigning", code: 14,
                          userInfo: [NSLocalizedDescriptionKey: "Could not create the signed IPA archive."])
        }
        guard let enumerator = FileManager.default.enumerator(
            at: extractionRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [],
            errorHandler: { _, _ in false }
        ) else {
            throw NSError(domain: "LunaAppleSigning", code: 15,
                          userInfo: [NSLocalizedDescriptionKey: "Could not enumerate the signed app bundle."])
        }
        for case let fileURL as URL in enumerator {
            let relativePath = String(fileURL.path.dropFirst(extractionRoot.path.count + 1))
            try outputArchive.addEntry(with: relativePath, relativeTo: extractionRoot, compressionMethod: .deflate)
        }
        signingStatus = "Pandora was signed locally. Sending the signed IPA to the paired device…"
        return try Data(contentsOf: outputURL, options: [.mappedIfSafe])
    }


    // MARK: - Cached installed IPA (Refresh App source)
    //
    // Refresh App must re-sign the already installed build, so the
    // unsigned IPA that produced the current installation is kept in
    // Application Support (excluded from backup; roughly 60 MB):
    //   cached.ipa / cached.json   - the installed build's unsigned IPA
    //   pending.ipa / pending.json - an update/import being installed
    // The pending pair is written before signing (so it survives iOS
    // closing Pandora while replacing it) and promoted to cached only
    // after a successful install, so a failed update never evicts the
    // installed build's cache. Only these two pairs are kept; anything
    // else in the folder is pruned. Caching failures are logged (when
    // the logger is enabled) and never fail an install.

    struct LunaCachedIPAMetadata: Codable {
        let version: String
        let build: String
        let bundleID: String
        let sha256: String
        let cachedAt: Date
    }

    private enum LunaCachedIPALookup {
        case ready(Data, LunaCachedIPAMetadata)
        case missing
        case corrupt
    }

    nonisolated private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private func cachedIPADirectory(create: Bool) throws -> URL {
        guard let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first else {
            throw NSError(domain: "LunaCachedIPA", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Application Support is unavailable."])
        }
        let directory = support.appendingPathComponent("PandoraCachedIPA", isDirectory: true)
        if create {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            excludeFromBackup(directory)
        }
        return directory
    }

    nonisolated private func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    /// Temp-file-then-replace within the cache folder, so a crash
    /// mid-write never leaves a truncated IPA/metadata in place.
    nonisolated private func atomicReplaceCachedFile(temp: URL, destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: destination)
        }
        excludeFromBackup(destination)
    }

    nonisolated private func pruneCachedIPADirectory(_ directory: URL) {
        let keep: Set<String> = ["cached.ipa", "cached.json", "pending.ipa", "pending.json"]
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        )) ?? []
        for item in contents where !keep.contains(item.lastPathComponent) {
            try? FileManager.default.removeItem(at: item)
        }
    }

    /// Version/build/bundle ID read from the IPA's own
    /// Payload/<App>.app/Info.plist; nil when the archive does not
    /// contain exactly one readable app bundle.
    nonisolated private static func ipaIdentity(
        from data: Data
    ) -> (version: String, build: String, bundleID: String)? {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Pandora-identity-\(UUID().uuidString).ipa")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard (try? data.write(to: tempURL, options: .atomic)) != nil,
              let archive = ZIPFoundation.Archive(url: tempURL, accessMode: .read) else {
            return nil
        }
        let plistEntries = archive.filter { entry in
            let components = entry.path.split(separator: "/")
            return components.count == 3
                && components[0] == "Payload"
                && components[1].hasSuffix(".app")
                && components[2] == "Info.plist"
        }
        guard plistEntries.count == 1, let entry = plistEntries.first else { return nil }
        var plistData = Data()
        do {
            _ = try archive.extract(
                entry, bufferSize: 64 * 1024, skipCRC32: false, progress: nil
            ) { chunk in
                plistData.append(chunk)
                if plistData.count > 16 * 1024 * 1024 {
                    throw NSError(domain: "LunaCachedIPA", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "IPA Info.plist is implausibly large."])
                }
            }
        } catch {
            return nil
        }
        guard let rawPlist = try? PropertyListSerialization.propertyList(
                from: plistData, options: [], format: nil
              ),
              let plist = rawPlist as? [String: Any],
              let version = plist["CFBundleShortVersionString"] as? String,
              let bundleID = plist["CFBundleIdentifier"] as? String else {
            return nil
        }
        let build: String
        if let buildString = plist["CFBundleVersion"] as? String {
            build = buildString
        } else if let buildNumber = plist["CFBundleVersion"] as? NSNumber {
            build = buildNumber.stringValue
        } else {
            return nil
        }
        return (version: version, build: build, bundleID: bundleID)
    }

    /// Stages an unsigned Pandora IPA as pending before signing.
    /// Returns false (logging only) when the IPA is not Pandora or
    /// cannot be cached; the install itself proceeds regardless.
    @discardableResult
    nonisolated func stagePendingCachedIPA(data: Data, sha256 knownSHA256: String? = nil) -> Bool {
        do {
            guard let identity = Self.ipaIdentity(from: data),
                  identity.bundleID == (Bundle.main.bundleIdentifier ?? "") else {
                Logger.shared.log("Cached IPA staging skipped: IPA identity is not Pandora.", type: "Sideloading")
                return false
            }
            let directory = try cachedIPADirectory(create: true)
            let tempIPA = directory.appendingPathComponent(".pending-\(UUID().uuidString).tmp")
            try data.write(to: tempIPA)
            try atomicReplaceCachedFile(
                temp: tempIPA,
                destination: directory.appendingPathComponent("pending.ipa")
            )
            let metadata = LunaCachedIPAMetadata(
                version: identity.version,
                build: identity.build,
                bundleID: identity.bundleID,
                sha256: knownSHA256 ?? Self.sha256Hex(data),
                cachedAt: Date()
            )
            let tempMetadata = directory.appendingPathComponent(".pending-\(UUID().uuidString).tmp")
            try JSONEncoder().encode(metadata).write(to: tempMetadata)
            try atomicReplaceCachedFile(
                temp: tempMetadata,
                destination: directory.appendingPathComponent("pending.json")
            )
            pruneCachedIPADirectory(directory)
            return true
        } catch {
            Logger.shared.log("Cached IPA staging failed: \(error.localizedDescription)", type: "Sideloading")
            return false
        }
    }

    /// Promotes the pending pair to cached after a successful install.
    /// Metadata is replaced before the IPA; the refresh lookup knows
    /// how to recover if the process dies between the two replaces.
    nonisolated func promotePendingCachedIPA() {
        do {
            let directory = try cachedIPADirectory(create: false)
            let pendingIPA = directory.appendingPathComponent("pending.ipa")
            let pendingMetadata = directory.appendingPathComponent("pending.json")
            guard FileManager.default.fileExists(atPath: pendingIPA.path),
                  FileManager.default.fileExists(atPath: pendingMetadata.path) else {
                discardPendingCachedIPA()
                return
            }
            try atomicReplaceCachedFile(
                temp: pendingMetadata,
                destination: directory.appendingPathComponent("cached.json")
            )
            try atomicReplaceCachedFile(
                temp: pendingIPA,
                destination: directory.appendingPathComponent("cached.ipa")
            )
            pruneCachedIPADirectory(directory)
        } catch {
            Logger.shared.log("Cached IPA promotion failed: \(error.localizedDescription)", type: "Sideloading")
        }
    }

    nonisolated func discardPendingCachedIPA() {
        guard let directory = try? cachedIPADirectory(create: false) else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("pending.ipa"))
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("pending.json"))
    }

    nonisolated private func deleteCachedIPA() {
        guard let directory = try? cachedIPADirectory(create: false) else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("cached.ipa"))
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("cached.json"))
    }

    /// Loads and fully verifies (metadata match, SHA256, and the
    /// IPA's own Info.plist) one cached pair. Returns nil when the
    /// pair is absent or describes a different build, and throws
    /// only for a pair that claims to be the installed build but is
    /// damaged.
    nonisolated private func verifiedCachedIPA(
        ipaURL: URL,
        metadataURL: URL,
        installedVersion: String,
        installedBuild: String,
        installedBundleID: String
    ) throws -> (Data, LunaCachedIPAMetadata)? {
        let fileManager = FileManager.default
        let hasIPA = fileManager.fileExists(atPath: ipaURL.path)
        let hasMetadata = fileManager.fileExists(atPath: metadataURL.path)
        guard hasIPA || hasMetadata else { return nil }
        guard hasIPA, hasMetadata,
              let metadataData = try? Data(contentsOf: metadataURL),
              let metadata = try? JSONDecoder().decode(LunaCachedIPAMetadata.self, from: metadataData) else {
            throw NSError(domain: "LunaCachedIPA", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Cached IPA metadata is unreadable."])
        }
        guard metadata.version == installedVersion,
              metadata.build == installedBuild,
              metadata.bundleID == installedBundleID else {
            return nil
        }
        guard let data = try? Data(contentsOf: ipaURL, options: [.mappedIfSafe]),
              !data.isEmpty, data.count <= 1_500_000_000,
              Self.sha256Hex(data) == metadata.sha256.lowercased(),
              let identity = Self.ipaIdentity(from: data),
              identity.version == metadata.version,
              identity.build == metadata.build,
              identity.bundleID == metadata.bundleID else {
            throw NSError(domain: "LunaCachedIPA", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "Cached IPA failed verification."])
        }
        return (data, metadata)
    }

    /// The unsigned IPA of the already installed build, for Refresh
    /// App. Never touches the network. A pending pair matching the
    /// installed build means an install landed but the process died
    /// before promotion, so it is promoted and used. A damaged cache
    /// is deleted and reported as corrupt; there is deliberately no
    /// latest-release download fallback.
    nonisolated private func loadCachedIPAForInstalledBuild() -> LunaCachedIPALookup {
        let installedVersion = Bundle.main.appVersion
        let installedBuild = Bundle.main.buildNumber
        let installedBundleID = Bundle.main.bundleIdentifier ?? ""
        guard let directory = try? cachedIPADirectory(create: false) else {
            return .missing
        }
        let cachedIPA = directory.appendingPathComponent("cached.ipa")
        let cachedMetadata = directory.appendingPathComponent("cached.json")
        let pendingIPA = directory.appendingPathComponent("pending.ipa")
        let pendingMetadata = directory.appendingPathComponent("pending.json")

        // Pending pair matching the installed build: promote and use.
        // (A lone pending.ipa is an interrupted promotion, handled
        // below, so it must not be discarded here.)
        do {
            if FileManager.default.fileExists(atPath: pendingIPA.path),
               FileManager.default.fileExists(atPath: pendingMetadata.path),
               let (data, metadata) = try verifiedCachedIPA(
                ipaURL: pendingIPA, metadataURL: pendingMetadata,
                installedVersion: installedVersion,
                installedBuild: installedBuild,
                installedBundleID: installedBundleID
            ) {
                promotePendingCachedIPA()
                return .ready(data, metadata)
            }
        } catch {
            discardPendingCachedIPA()
        }

        // Interrupted promotion: cached.json already describes the
        // installed build and pending.ipa still holds its IPA.
        if !FileManager.default.fileExists(atPath: pendingMetadata.path),
           FileManager.default.fileExists(atPath: pendingIPA.path),
           let metadataData = try? Data(contentsOf: cachedMetadata),
           let metadata = try? JSONDecoder().decode(LunaCachedIPAMetadata.self, from: metadataData),
           metadata.version == installedVersion,
           metadata.build == installedBuild,
           metadata.bundleID == installedBundleID,
           let data = try? Data(contentsOf: pendingIPA, options: [.mappedIfSafe]),
           Self.sha256Hex(data) == metadata.sha256.lowercased() {
            try? atomicReplaceCachedFile(temp: pendingIPA, destination: cachedIPA)
            pruneCachedIPADirectory(directory)
            return .ready(data, metadata)
        }

        do {
            if let (data, metadata) = try verifiedCachedIPA(
                ipaURL: cachedIPA, metadataURL: cachedMetadata,
                installedVersion: installedVersion,
                installedBuild: installedBuild,
                installedBundleID: installedBundleID
            ) {
                // Any pending pair left over is a stale failed attempt.
                discardPendingCachedIPA()
                return .ready(data, metadata)
            }
        } catch {
            deleteCachedIPA()
            discardPendingCachedIPA()
            Logger.shared.log("Cached IPA was damaged and has been removed.", type: "Sideloading")
            return .corrupt
        }

        // No usable cache for the installed build (never cached, or
        // the cache holds a different build from an external
        // install). Drop stale pending data; keep a valid cached
        // pair untouched for the next update to replace.
        discardPendingCachedIPA()
        return .missing
    }

    private func makeLunaUpdateSession(delegate: LunaUpdateDownloadDelegate) -> URLSession {
        let configuration = URLSessionConfiguration.default
        // Explicitly permit cellular downloads; users can opt out in settings.
        configuration.allowsCellularAccess =
            UserDefaults.standard.object(forKey: "lunaUpdatesAllowCellular") as? Bool ?? true
        configuration.allowsExpensiveNetworkAccess = true
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60
        configuration.waitsForConnectivity = true
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    /// Downloads with progress, resuming from partial data when the
    /// connection drops instead of restarting a several-hundred-MB IPA.
    private func downloadUpdateIPA(session: URLSession, delegate: LunaUpdateDownloadDelegate, url: URL) async throws -> URL {
        var resumeData: Data?
        var lastError: Error?
        for attempt in 1...3 {
            do {
                let location = try await delegate.download(session: session, url: url, resumeData: resumeData)
                // Move out of the delegate's temporary location before
                // returning; URLSession deletes it after the callback.
                let stable = FileManager.default.temporaryDirectory
                    .appendingPathComponent("Pandora-update-\(UUID().uuidString).ipa")
                try FileManager.default.moveItem(at: location, to: stable)
                return stable
            } catch let error as NSError {
                lastError = error
                if let data = error.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
                    resumeData = data
                }
                guard attempt < 3, !Task.isCancelled else { break }
                signingStatus = "Download interrupted. \(resumeData == nil ? "Retrying" : "Resuming") (attempt \(attempt + 1) of 3)…"
                try await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000)
            }
        }
        throw lastError ?? URLError(.unknown)
    }

    /// Update: the only path that downloads the latest release.
    func updateLunaFromLatestBuild() async {
        await installLatestLunaUpdate()
    }

    /// Refresh App: re-sign and reinstall the ALREADY INSTALLED build
    /// in place to extend the signing expiry. The source is the
    /// cached unsigned IPA of the installed version/build (stored by
    /// the last successful in-app update/install); Refresh never
    /// checks for or downloads a newer release. The release is a
    /// single rolling `luna-sideload-latest` tag with no per-version
    /// assets, so when no matching cache exists (first refresh after
    /// an external sideload) it stops and asks for one Update first
    /// instead of silently downloading the latest build.
    func refreshApp() async {
        guard !isUpdatingLuna else { return }
        // Refresh is meaningless without the full install chain, so
        // fail fast with the exact missing piece.
        guard authenticatedSession != nil, selectedTeam != nil else {
            signingStatus = "Refresh App needs your Apple Account: sign in above and select your team first."
            return
        }
        let hasRemotePairing = ((try? await SideloadingPairingVault.shared.loadRemotePairingRecord()) ?? nil)?.isPaired == true
        let hasPairing: Bool
        if hasRemotePairing {
            hasPairing = true
        } else {
            hasPairing = ((try? await SideloadingPairingVault.shared.loadRecord()) ?? nil) != nil
        }
        guard hasPairing else {
            signingStatus = "Refresh App needs pairing: create the on-device pairing file or import a Lockdown pairing file in Pairing and connection below first."
            return
        }
        guard !SideloadingLoopbackVPNStatus.detectTransports().isEmpty else {
            signingStatus = "Refresh App needs the Loopback tunnel: enable the Loopback tunnel in WireGuard (on Wi-Fi) or LocalDevVPN, then return to Pandora and tap Refresh App again."
            return
        }
        isUpdatingLuna = true
        activeInstallMode = .refresh
        updateDownloadProgress = nil
        signingStatus = "Refreshing Pandora v\(Bundle.main.appVersion): re-signing the installed build…"
        defer {
            isUpdatingLuna = false
            activeInstallMode = nil
            updateDownloadProgress = nil
        }
        switch loadCachedIPAForInstalledBuild() {
        case .ready(let ipaData, let metadata):
            do {
                try await signAndInstallInPlace(
                    unsignedData: ipaData, mode: .refresh, sha256: metadata.sha256
                )
            } catch {
                signingStatus = "Refresh App stopped safely: \(Self.userFacingAppleMessage(for: error))"
            }
        case .missing:
            signingStatus = "Refresh App re-signs the installed Pandora v\(Bundle.main.appVersion) (build \(Bundle.main.buildNumber)), but no cached copy of it is stored yet. Tap Update once so Pandora can cache it; after that, Refresh works without downloading."
        case .corrupt:
            signingStatus = "The cached copy of Pandora v\(Bundle.main.appVersion) was damaged and has been removed, so Refresh App cannot re-sign it. Tap Update once to store a fresh copy."
        }
    }

    private func installLatestLunaUpdate() async {
        guard !isUpdatingLuna else { return }
        // Downloading/verifying the update must not require sign-in:
        // only signing/installing does. Refusing up front looked like
        // Luna rejecting its own version and blocked the download.
        isUpdatingLuna = true
        activeInstallMode = .update
        updateDownloadProgress = nil
        signingStatus = "Checking the latest official Pandora build…"
        defer {
            isUpdatingLuna = false
            activeInstallMode = nil
            updateDownloadProgress = nil
        }
        let downloadDelegate = LunaUpdateDownloadDelegate { [weak self] fraction in
            Task { @MainActor in
                guard let self, self.isUpdatingLuna else { return }
                self.updateDownloadProgress = fraction
                self.signingStatus = "Downloading the latest Pandora build… \(Int(fraction * 100))%"
            }
        }
        let updateSession = makeLunaUpdateSession(delegate: downloadDelegate)
        defer { updateSession.invalidateAndCancel() }
        do {
            let ipaURL = URL(string: "https://github.com/lidiadrac4-coder/Skyler/releases/download/luna-sideload-latest/Luna-latest-unsigned.ipa")!
            let checksumURL = URL(string: ipaURL.absoluteString + ".sha256")!
            // Fetch the tiny checksum first so a missing/broken release
            // fails in seconds, not after downloading the whole IPA.
            let (checksumData, checksumResponse) = try await updateSession.data(from: checksumURL)
            guard (checksumResponse as? HTTPURLResponse)?.statusCode == 200,
                  let expected = String(data: checksumData, encoding: .utf8)?
                    .split(whereSeparator: \.isWhitespace).first?.lowercased(),
                  expected.count == 64,
                  expected.allSatisfy({ $0.isHexDigit }) else {
                throw NSError(domain: "LunaSelfUpdate", code: 22,
                              userInfo: [NSLocalizedDescriptionKey: "The Pandora release checksum could not be read. Try again in a few minutes."])
            }
            // Compare versions for the status line only. Never refuse:
            // Update reinstalling the same version is harmless, and a
            // stale/misparsed release version must not block it.
            let outcome = await GitHubReleaseChecker.checkForUpdates(force: true)
            switch outcome {
            case .updateAvailable(let version):
                signingStatus = "Pandora \(version) is available (installed: \(Bundle.main.appVersion)). Downloading…"
            case .upToDate(let version):
                signingStatus = "Installed Pandora \(version) is current; reinstalling the latest build…"
            case .failed, .skipped:
                signingStatus = "Downloading the latest Pandora build over Wi-Fi or cellular…"
            }
            let downloadURL = try await downloadUpdateIPA(session: updateSession, delegate: downloadDelegate, url: ipaURL)
            defer { try? FileManager.default.removeItem(at: downloadURL) }
            let values = try downloadURL.resourceValues(forKeys: [.fileSizeKey])
            guard let size = values.fileSize, size > 0, size <= 1_500_000_000 else {
                throw NSError(domain: "LunaSelfUpdate", code: 21,
                              userInfo: [NSLocalizedDescriptionKey: "The downloaded Pandora IPA is empty or exceeds the 1.5 GB safety limit."])
            }
            let ipaData = try Data(contentsOf: downloadURL, options: [.mappedIfSafe])
            signingStatus = "Verifying the download…"
            let actual = SHA256.hash(data: ipaData).map { String(format: "%02x", $0) }.joined()
            guard actual == expected else {
                throw NSError(domain: "LunaSelfUpdate", code: 23,
                              userInfo: [NSLocalizedDescriptionKey: "Pandora IPA checksum verification failed, so nothing was installed. This can happen while a new build is publishing; try again in a few minutes."])
            }
            signingStatus = "Checksum verified. Creating fresh signing profiles so the expiry extends…"
            guard authenticatedSession != nil, selectedTeam != nil else {
                throw NSError(domain: "LunaSelfUpdate", code: 26,
                              userInfo: [NSLocalizedDescriptionKey: "The latest Pandora build downloaded and verified successfully. Sign in to your Apple Account and select your team above, then tap Update again to sign and install it."])
            }
            try await signAndInstallInPlace(
                unsignedData: ipaData, mode: .update, sha256: expected
            )
        } catch {
            signingStatus = "Pandora update stopped safely: \(Self.userFacingAppleMessage(for: error))"
        }
    }

    /// Shared sign -> install tail for Update (downloaded latest IPA)
    /// and Refresh App (cached installed-build IPA). Fresh profiles
    /// are forced on every in-place install, with the error-35
    /// certificate recovery inside createOrRenewSigningIdentity, and
    /// signedIPAIfConfigured keeps the zip-slip/bundle checks. For an
    /// update the unsigned IPA is staged as the pending cache before
    /// signing and promoted only after a successful install, so the
    /// cache always holds the installed build; a refresh leaves the
    /// cache exactly as it was.
    private func signAndInstallInPlace(
        unsignedData: Data,
        mode: LunaInstallMode,
        sha256: String?
    ) async throws {
        let stagedPendingCache = mode == .update
            && stagePendingCachedIPA(data: unsignedData, sha256: sha256)
        do {
            let connection = SideloadingRemotePairingConnection.shared
            await connection.listInstalledApps()
            let lunaBundleID = Bundle.main.bundleIdentifier ?? "app.luna.player"
            guard connection.installedApps.contains(where: { $0.bundleID == lunaBundleID }) else {
                throw NSError(domain: "LunaSelfUpdate", code: 25,
                              userInfo: [NSLocalizedDescriptionKey: "Pandora could not verify the existing installation through the saved pairing. Check the Loopback tunnel and pairing connection, then retry. Details: \(connection.statusText)"])
            }
            let signingUDID = effectiveDeviceUDID(connectionUDID: connection.deviceUDID)
            var reusedStoredProfiles = false
            if !signingUDID.isEmpty {
                // Fresh profiles on every in-place install: reinstalling
                // under the existing profile keeps its old expiry, so a
                // "refresh" that reused it would not extend anything.
                let renewed = await createOrRenewSigningIdentity(
                    deviceUDID: signingUDID,
                    forceNewProvisioningProfiles: true
                )
                if !renewed {
                    // Surface the exact renewal failure instead of
                    // falling through to a generic identity error.
                    throw NSError(domain: "LunaSelfUpdate", code: 27,
                                  userInfo: [NSLocalizedDescriptionKey: signingStatus])
                }
            } else {
                reusedStoredProfiles = true
                // RemotePairing inventory does not expose the device UDID
                // and no manual UDID is saved. Reuse a still-valid locally
                // stored signing identity if one exists;
                // signedIPAIfConfigured performs the expiry checks.
                signingStatus = "Device UDID is unavailable through RemotePairing and no manual UDID is saved. Reusing the saved signing identity if it is still valid…"
            }
            let signedData = try await signedIPAIfConfigured(data: unsignedData)
            signingStatus = mode == .refresh
                ? "Reinstalling Pandora v\(Bundle.main.appVersion) with the fresh signing profiles. iOS will validate the signature before replacing Pandora…"
                : "Installing the verified update. iOS will validate the signature before replacing Pandora…"
            let installed = await SideloadingRemotePairingConnection.shared.installIPA(data: signedData)
            if installed {
                if stagedPendingCache {
                    promotePendingCachedIPA()
                }
                refreshSigningExpiryStatus()
                if mode == .refresh {
                    signingStatus = reusedStoredProfiles
                        ? "Pandora v\(Bundle.main.appVersion) was reinstalled in place, but no device UDID was available, so the stored signing profiles were reused and the expiry may not have extended. \(signingExpiryStatus) Paste your UDID in Pairing and connection, then tap Refresh App again. Your data is preserved; reopen Pandora if iOS closed it during replacement."
                        : "App refreshed: Pandora v\(Bundle.main.appVersion) was re-signed with fresh provisioning profiles and reinstalled in place, so its app container and locally stored preferences, collections, bookmarks and ratings are preserved. \(signingExpiryStatus) Reopen Pandora if iOS closed it during replacement."
                } else {
                    signingStatus = "Pandora updated in place. iOS upgraded the existing bundle without uninstalling it, so its app container and locally stored preferences, collections, bookmarks and ratings are preserved. \(signingExpiryStatus) Reopen Pandora if iOS closed it during replacement."
                }
            } else {
                if stagedPendingCache {
                    discardPendingCachedIPA()
                }
                signingStatus = SideloadingRemotePairingConnection.shared.installStatus
            }
        } catch {
            if stagedPendingCache {
                discardPendingCachedIPA()
            }
            throw error
        }
    }

    func selectTeam(_ team: Team) {
        selectedTeam = team
        persistSessionToKeychain()
        status = "Developer team selected: \(team.name)."
        Task { await refreshAccountQuotas() }
    }

    private func persistActiveAccount() {
        guard let authenticatedSession, let selectedTeam else { return }
        let email = authenticatedSession.account.appleID
        if let index = savedAccounts.firstIndex(where: {
            $0.appleID.caseInsensitiveCompare(email) == .orderedSame && $0.team.identifier == selectedTeam.identifier
        }) {
            savedAccounts[index] = SavedAppleDeveloperAccount(
                appleID: email, authSession: authenticatedSession, team: selectedTeam,
                appIDs: savedAccounts[index].appIDs, quotaUpdatedAt: savedAccounts[index].quotaUpdatedAt
            )
        } else {
            savedAccounts.append(SavedAppleDeveloperAccount(
                appleID: email, authSession: authenticatedSession, team: selectedTeam,
                appIDs: [], quotaUpdatedAt: nil
            ))
        }
        if let data = try? JSONEncoder().encode(savedAccounts) {
            Self.saveKeychainData(data, account: "apple-developer-accounts")
        }
    }

    func refreshAccountQuotas() async {
        guard !savedAccounts.isEmpty else {
            quotaStatus = "Sign in to see App ID usage for each Developer Team."
            return
        }
        guard !isRefreshingQuotas else { return }
        isRefreshingQuotas = true
        defer { isRefreshingQuotas = false }

        var refreshed = savedAccounts
        var failedTeams = Set<String>()
        // Apple exposes App IDs at the team level. Fetch once per Team ID,
        // then share that exact inventory across every saved login on the team.
        let teamGroups = Dictionary(grouping: refreshed.indices, by: { refreshed[$0].team.identifier })
        for (teamID, indices) in teamGroups {
            guard let firstIndex = indices.first else { continue }
            do {
                let appIDs = try await portal.fetchAppIDs(
                    for: refreshed[firstIndex].team,
                    session: refreshed[firstIndex].authSession.session
                )
                for index in indices {
                    refreshed[index].appIDs = appIDs
                    refreshed[index].quotaUpdatedAt = Date()
                }
            } catch {
                failedTeams.insert(teamID)
                // Preserve last known team inventory, but never present it as freshly verified.
            }
        }
        savedAccounts = refreshed
        if let data = try? JSONEncoder().encode(refreshed) {
            Self.saveKeychainData(data, account: "apple-developer-accounts")
        }

        let groupedSummaries = Dictionary(grouping: refreshed, by: { $0.team.identifier })
        let summaries = groupedSummaries.values.compactMap { accounts -> String? in
            guard let account = accounts.first else { return nil }
            let emails = accounts.map(\.appleID).joined(separator: ", ")
            let teamLabel = "\(account.team.name) [\(account.team.identifier)]"
            guard account.team.type == .free else {
                return "\(teamLabel): \(emails) · paid/organization team (no free 10-App-ID limit)"
            }
            let active = account.appIDs.filter { $0.expirationDate.map { $0 > Date() } ?? true }.count
            let remaining = max(0, 10 - active)
            let freshness: String
            if failedTeams.contains(account.team.identifier) {
                freshness = account.quotaUpdatedAt.map { "refresh failed; cached \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "refresh failed; no verified count"
            } else if let checked = account.quotaUpdatedAt {
                freshness = "checked \(checked.formatted(date: .abbreviated, time: .shortened))"
            } else {
                freshness = "not yet verified"
            }
            return "\(teamLabel): \(remaining)/10 App IDs available (\(active) active; shared by \(emails); \(freshness))"
        }.sorted()
        quotaStatus = summaries.joined(separator: "\n")
    }

    private func activateBestAccount(for bundleIdentifiers: [String]) async throws {
        guard !savedAccounts.isEmpty else {
            persistActiveAccount()
            if let team = selectedTeam,
               Self.keychainData(account: "luna-install-team-identifier") == nil {
                Self.saveKeychainData(Data(team.identifier.utf8), account: "luna-install-team-identifier")
            }
            return
        }
        await refreshAccountQuotas()
        let now = Date()
        let uniqueBundleIdentifiers = Array(Set(bundleIdentifiers))
        func hasReusableIDs(_ account: SavedAppleDeveloperAccount) -> Bool {
            uniqueBundleIdentifiers.allSatisfy { bundleID in
                account.appIDs.contains(where: {
                    $0.bundleIdentifier == bundleID && ($0.expirationDate.map { $0 > now } ?? true)
                })
            }
        }
        let activeAppleID = authenticatedSession?.account.appleID
        let activeTeamID = selectedTeam?.identifier
        let orderedAccounts = savedAccounts.sorted { lhs, rhs in
            let lhsIsActive = lhs.appleID.caseInsensitiveCompare(activeAppleID ?? "") == .orderedSame
                && lhs.team.identifier == activeTeamID
            let rhsIsActive = rhs.appleID.caseInsensitiveCompare(activeAppleID ?? "") == .orderedSame
                && rhs.team.identifier == activeTeamID
            return lhsIsActive && !rhsIsActive
        }
        // An installed iOS app can only be updated in place when its signing
        // team/application-identifier prefix remains stable. Never rotate to a
        // different Personal Team merely because another account has quota.
        let pinnedTeamID = Self.keychainData(account: "luna-install-team-identifier")
            .flatMap { String(data: $0, encoding: .utf8) }
            ?? activeTeamID
        let compatibleAccounts = orderedAccounts.filter { account in
            guard let pinnedTeamID else { return true }
            return account.team.identifier == pinnedTeamID
        }
        let chosen = compatibleAccounts.first(where: hasReusableIDs)
            ?? compatibleAccounts.first(where: { account in
                guard account.team.type == .free else { return true }
                let active = account.appIDs.filter { $0.expirationDate.map { $0 > now } ?? true }.count
                let existing = Set(account.appIDs.filter { $0.expirationDate.map { $0 > now } ?? true }.map(\.bundleIdentifier))
                let requiredNew = uniqueBundleIdentifiers.filter { !existing.contains($0) }.count
                return max(0, 10 - active) >= requiredNew
            })
        guard let chosen else {
            let hasOtherTeams = orderedAccounts.contains { $0.team.identifier != pinnedTeamID }
            let message = hasOtherTeams
                ? "The other saved Apple Account belongs to a different Apple Developer Team. iOS cannot safely update the existing Pandora installation across signing teams. Add/use an account invited to the original team, or keep using the original account; Pandora will not switch teams and risk your saved data."
                : "All saved accounts on Pandora's original signing team have used their available App ID slots. Wait for an App ID to expire or add another Apple Account that belongs to the same developer team."
            throw NSError(domain: "LunaAppleAccount", code: 30,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
        if Self.keychainData(account: "luna-install-team-identifier") == nil {
            Self.saveKeychainData(Data(chosen.team.identifier.utf8), account: "luna-install-team-identifier")
        }
        authenticatedSession = chosen.authSession
        selectedTeam = chosen.team
        appleID = chosen.appleID
        teams = [chosen.team]
        persistSessionToKeychain()
        status = "Using \(chosen.appleID) (\(chosen.team.name)) for signing."
    }

    func removeSavedAccount(_ account: SavedAppleDeveloperAccount) {
        let wasActive = authenticatedSession?.account.appleID.caseInsensitiveCompare(account.appleID) == .orderedSame
            && selectedTeam?.identifier == account.team.identifier
        savedAccounts.removeAll { $0.id == account.id }
        if let data = try? JSONEncoder().encode(savedAccounts), !savedAccounts.isEmpty {
            Self.saveKeychainData(data, account: "apple-developer-accounts")
        } else {
            Self.deleteKeychainData(account: "apple-developer-accounts")
        }
        if wasActive {
            let pinnedTeamID = Self.keychainData(account: "luna-install-team-identifier")
                .flatMap { String(data: $0, encoding: .utf8) }
            let replacement = savedAccounts.first(where: { $0.team.identifier == pinnedTeamID })
                ?? (pinnedTeamID == nil ? savedAccounts.first : nil)
            if let replacement {
                authenticatedSession = replacement.authSession
                selectedTeam = replacement.team
                appleID = replacement.appleID
                teams = [replacement.team]
                persistSessionToKeychain()
            } else {
                authenticatedSession = nil
                selectedTeam = nil
                teams = []
                Self.deleteKeychainData(account: "apple-auth-session")
                Self.deleteKeychainData(account: "apple-developer-team")
            }
        }
        Task { await refreshAccountQuotas() }
    }

    private func awaitVerification(_ request: TwoFactorRequest) async throws -> TwoFactorResponse {
        verificationWasRequested = true
        verificationCodeSubmitted = false
        isResendingCode = false
        return try await withCheckedThrowingContinuation { continuation in
            verificationCode = ""
            twoFactorRequest = request
            verificationContinuation = continuation
        }
    }

    func respondToVerification(_ response: TwoFactorResponse) {
        guard let continuation = verificationContinuation else { return }
        verificationContinuation = nil
        twoFactorRequest = nil
        continuation.resume(returning: response)
    }

    /// Extracts the 6-digit code from typed/pasted text. Pasted SMS
    /// codes arrive domain-bound ("@apple.com #123456"), so prefer the
    /// #-marked code over the first digits in the text.
    static func extractVerificationCode(from raw: String) -> String {
        if let match = raw.range(of: #"#(\d{6})"#, options: .regularExpression) {
            return String(raw[match].dropFirst())
        }
        return String(raw.filter { $0.isASCII && $0.isNumber }.prefix(6))
    }

    /// Asks Apple to send a new code on the SAME sign-in session
    /// (same dsid/idms token + anisette identity inside SideSign's
    /// 2FA loop): no password re-entry, no new identity, so the new
    /// code is bound to the session the user is already in.
    func resendVerificationCode() {
        guard verificationContinuation != nil, !isResendingCode,
              let request = twoFactorRequest else { return }
        if let lastCodeResendDate, Date().timeIntervalSince(lastCodeResendDate) < 30 {
            status = "Wait a few seconds before requesting another code."
            return
        }
        isResendingCode = true
        lastCodeResendDate = Date()
        verificationCode = ""
        verificationCodeSubmitted = false
        status = "Sending a new verification code…"
        switch request {
        case .trustedDevice:
            respondToVerification(.requestTrustedDevice)
        case .sms(_, let activeID, _):
            respondToVerification(.requestSMS(phoneID: activeID))
        case .voice(_, let activeID, _):
            respondToVerification(.requestVoice(phoneID: activeID))
        case .selectDeliveryMethod:
            isResendingCode = false
        }
    }

    func submitVerificationCode() {
        // Exactly six digits, submitted once per request: pasted codes
        // may carry spaces/domain-binding, and the field's auto-submit
        // plus a manual tap must not send it twice.
        let code = Self.extractVerificationCode(from: verificationCode)
        guard code.count == 6, !verificationCodeSubmitted else { return }
        verificationCodeSubmitted = true
        verificationCode = code
        respondToVerification(.verificationCode(code))
    }

    private static func keychainData(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.eclipse.sideloading.apple",
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    @discardableResult
    private static func saveKeychainData(_ data: Data, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.eclipse.sideloading.apple",
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    private static func deleteKeychainData(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.eclipse.sideloading.apple",
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// URLSession download delegate giving the self-update progress and
/// resume data. One download at a time (the update flow is serial).
final class LunaUpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let progressHandler: (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var lastReportedPercent = -1

    init(progressHandler: @escaping (Double) -> Void) {
        self.progressHandler = progressHandler
    }

    func download(session: URLSession, url: URL, resumeData: Data?) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            lastReportedPercent = -1
            let task: URLSessionDownloadTask
            if let resumeData {
                task = session.downloadTask(withResumeData: resumeData)
            } else {
                task = session.downloadTask(with: url)
            }
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        let percent = Int(fraction * 100)
        guard percent != lastReportedPercent else { return }
        lastReportedPercent = percent
        progressHandler(min(max(fraction, 0), 1))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // The file is deleted when this callback returns, so copy it
        // to a stable temporary location synchronously here.
        let stable = FileManager.default.temporaryDirectory
            .appendingPathComponent("Pandora-download-\(UUID().uuidString).ipa")
        do {
            try FileManager.default.copyItem(at: location, to: stable)
            if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
                try? FileManager.default.removeItem(at: stable)
                continuation?.resume(throwing: NSError(
                    domain: "LunaSelfUpdate", code: 20,
                    userInfo: [NSLocalizedDescriptionKey: "The Luna release server did not return a successful IPA download (\(http.statusCode)). Try again in a few minutes."]))
            } else {
                continuation?.resume(returning: stable)
            }
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let continuation else { return }
        self.continuation = nil
        continuation.resume(throwing: error)
    }
}

struct SideloadingSettingsView: View {
    private let wireGuardURL = URL(string: "https://apps.apple.com/app/wireguard/id1441195209")!

    @State private var pairingImporterPresented = false
    @State private var ipaImporterPresented = false
    @State private var pairingRecordStatus: String?
    @State private var hasStoredPairingRecord = false
    @StateObject private var appleAccount = SideloadingAppleAccountService.shared
    @StateObject private var pairingHost = SideloadingPairingHost.shared
    @StateObject private var loopback = SideloadingWireGuardServer.shared
    @StateObject private var connection = SideloadingRemotePairingConnection.shared
    @State private var loopbackError: String?
    @AppStorage("lunaUpdatesAllowCellular", store: .standard)
    private var allowCellularUpdates = true

    /// Why Refresh App cannot run right now, shown under its button.
    /// The service re-checks the same conditions before re-signing
    /// the cached installed build (Refresh never downloads).
    private var refreshDisabledReasons: [String] {
        var reasons: [String] = []
        if appleAccount.authenticatedSession == nil || appleAccount.selectedTeam == nil {
            reasons.append("sign in to your Apple Account and select your team above")
        }
        if !pairingHost.hasStoredPairingFile && !hasStoredPairingRecord {
            reasons.append("pairing is missing (create the on-device pairing file or import a Lockdown pairing file below)")
        }
        if loopback.detectedTransports.isEmpty {
            reasons.append("the Loopback tunnel is off (enable it in WireGuard on Wi-Fi, or LocalDevVPN)")
        }
        return reasons
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                LunaScrollingPageHeading("Sideloading")
                GlassSection(header: "Apple Account and signing") {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Apple Account email", text: $appleAccount.appleID)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.emailAddress)
                            .autocorrectionDisabled()
                        SecureField("Apple Account password", text: $appleAccount.password)
                            .textContentType(.password)
                        Toggle("Remember password securely for renewal", isOn: Binding(
                            get: { appleAccount.rememberPassword },
                            set: { appleAccount.setRememberPassword($0) }
                        ))
                            .font(.footnote)
                        Button {
                            Task { await appleAccount.signIn() }
                        } label: {
                            Label(appleAccount.isSigningIn ? "Signing in…" : "Sign in to Apple Account",
                                  systemImage: appleAccount.isSigningIn ? "hourglass" : "person.badge.key")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.lunaLiquidGlassProminent)
                        .disabled(appleAccount.isSigningIn)
                        Text(appleAccount.status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        if let request = appleAccount.twoFactorRequest {
                            Divider()
                            switch request {
                            case .selectDeliveryMethod(_, let phones):
                                Text("Apple requires two-factor authentication.")
                                    .font(.subheadline.weight(.semibold))
                                Button {
                                    appleAccount.respondToVerification(.requestTrustedDevice)
                                } label: {
                                    Label("Send a code to a trusted Apple device", systemImage: "iphone")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.lunaLiquidGlass)
                                ForEach(phones) { phone in
                                    Button {
                                        appleAccount.respondToVerification(.requestSMS(phoneID: phone.id))
                                    } label: {
                                        Label("Text a code to \(phone.number)", systemImage: "message")
                                            .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.lunaLiquidGlass)
                                }
                                ForEach(phones) { phone in
                                    Button {
                                        appleAccount.respondToVerification(.requestVoice(phoneID: phone.id))
                                    } label: {
                                        Label("Call \(phone.number)", systemImage: "phone")
                                            .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.lunaLiquidGlass)
                                }
                            case .trustedDevice(let error):
                                Text(error.map { SideloadingAppleAccountService.userFacingAppleMessage(forRawMessage: $0) } ?? "Enter the verification code shown on your trusted device.")
                                    .font(.footnote)
                                verificationCodeField
                            case .sms(_, _, let error):
                                Text(error.map { SideloadingAppleAccountService.userFacingAppleMessage(forRawMessage: $0) } ?? "Enter the SMS verification code.")
                                    .font(.footnote)
                                verificationCodeField
                            case .voice(_, _, let error):
                                Text(error.map { SideloadingAppleAccountService.userFacingAppleMessage(forRawMessage: $0) } ?? "Enter the phone-call verification code.")
                                    .font(.footnote)
                                verificationCodeField
                            }
                            Button(role: .cancel) {
                                appleAccount.respondToVerification(.cancel)
                            } label: {
                                Label("Cancel Apple sign-in", systemImage: "xmark")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.lunaLiquidGlass)
                        }

                        Button {
                            Task {
                                let connection = SideloadingRemotePairingConnection.shared
                                if connection.deviceUDID == nil,
                                   appleAccount.effectiveDeviceUDID(connectionUDID: nil).isEmpty {
                                    await connection.listInstalledApps()
                                }
                                await appleAccount.createOrRenewSigningIdentity(
                                    deviceUDID: appleAccount.effectiveDeviceUDID(connectionUDID: connection.deviceUDID)
                                )
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "signature")
                                Text("Create / renew signing certificate and profile")
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.85)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.lunaLiquidGlassProminent)
                        .disabled(appleAccount.selectedTeam == nil || appleAccount.isSigningIn)
                        Text(appleAccount.signingStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text(appleAccount.signingExpiryStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let progress = appleAccount.updateDownloadProgress {
                            ProgressView(value: progress)
                                .accessibilityLabel("Update download progress")
                        }

                        Toggle("Allow cellular data for Pandora updates", isOn: $allowCellularUpdates)
                            .font(.footnote)

                        Button {
                            Task { await appleAccount.updateLunaFromLatestBuild() }
                        } label: {
                            Label(appleAccount.activeInstallMode == .update ? "Updating Pandora…" : "Update Pandora to latest build",
                                  systemImage: appleAccount.activeInstallMode == .update ? "hourglass" : "arrow.down.app")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.lunaLiquidGlassProminent)
                        .disabled(appleAccount.isUpdatingLuna)

                        Button {
                            Task { await appleAccount.refreshApp() }
                        } label: {
                            Label(appleAccount.activeInstallMode == .refresh ? "Refreshing app…" : "Refresh App — re-sign v\(Bundle.main.appVersion)",
                                  systemImage: appleAccount.activeInstallMode == .refresh ? "hourglass" : "clock.arrow.circlepath")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.lunaLiquidGlassProminent)
                        .disabled(appleAccount.isUpdatingLuna || !refreshDisabledReasons.isEmpty)
                        if !refreshDisabledReasons.isEmpty {
                            Text("Refresh App is unavailable: \(refreshDisabledReasons.joined(separator: "; ")).")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if !appleAccount.savedAccounts.isEmpty {
                            Divider()
                            HStack {
                                Text("Apple Account App ID allowance")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Button {
                                    Task { await appleAccount.refreshAccountQuotas() }
                                } label: {
                                    if appleAccount.isRefreshingQuotas {
                                        ProgressView()
                                    } else {
                                        Image(systemName: "arrow.clockwise")
                                    }
                                }
                                .disabled(appleAccount.isRefreshingQuotas)
                                .accessibilityLabel("Refresh App ID allowance")
                            }
                            Text(appleAccount.quotaStatus)
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                            ForEach(appleAccount.savedAccounts) { account in
                                HStack(alignment: .center) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(account.appleID)
                                            .font(.subheadline.weight(.medium))
                                        Text(account.team.name + " · Team \(account.team.identifier)" + (account.team.type == .free ? " · Free Personal Team" : " · \(account.team.type.displayName)"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if account.team.type == .free {
                                            let active = account.appIDs.filter { $0.expirationDate.map { $0 > Date() } ?? true }.count
                                            Text("\(max(0, 10 - active)) of 10 App IDs available")
                                                .font(.caption.monospaced())
                                                .foregroundStyle(active >= 10 ? Color.red : Color.secondary)
                                        }
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        appleAccount.removeSavedAccount(account)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Remove \(account.appleID)")
                                }
                            }
                            Button {
                                Task { await appleAccount.refreshAccountQuotas() }
                            } label: {
                                Label("Check Apple Account limits now", systemImage: "gauge.with.dots.needle.67")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.lunaLiquidGlass)
                        }

                        if !appleAccount.teams.isEmpty {
                            Text("Developer teams")
                                .font(.subheadline.weight(.semibold))
                            ForEach(appleAccount.teams) { team in
                                Button {
                                    appleAccount.selectTeam(team)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(team.name)
                                            Text(team.type.displayName)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if appleAccount.selectedTeam?.identifier == team.identifier {
                                            Image(systemName: "checkmark.circle.fill")
                                        }
                                    }
                                }
                                .buttonStyle(.lunaLiquidGlass)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }

                GlassSection(header: "Pairing and connection") {
                    VStack(alignment: .leading, spacing: 10) {
                        if #available(iOS 27.0, *) {

                            Button {
                                Task {
                                    do {
                                        _ = try await pairingHost.generatePairingFile()
                                        pairingRecordStatus = "On-device pairing completed."
                                    } catch {
                                        pairingRecordStatus = error.localizedDescription
                                    }
                                }
                            } label: {
                                Label(
                                    pairingHost.hasStoredPairingFile ? "Regenerate on-device pairing file" : "Create pairing file on this iPhone",
                                    systemImage: (pairingHost.isPairing || pairingHost.isPreparing) ? "hourglass" : "lock.iphone"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.lunaLiquidGlassProminent)
                            .disabled(pairingHost.isPairing || pairingHost.isPreparing)

                            if pairingHost.isPairing {
                                Button(role: .cancel) {
                                    pairingHost.cancelPairing()
                                } label: {
                                    Label("Cancel pairing", systemImage: "xmark")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.lunaLiquidGlass)
                            }

                            Text(pairingHost.status)
                                .font(.footnote)
                                .foregroundStyle(.secondary)

                            if let pairingCode = pairingHost.pairingCode {
                                Text("Pairing code: \(pairingCode)")
                                    .font(.title2.monospaced().weight(.semibold))
                                    .textSelection(.enabled)
                            }

                            if pairingHost.hasAnyStoredRecord {
                                Button(role: .destructive) {
                                    Task {
                                        do {
                                            try await pairingHost.forgetPairingFile()
                                        } catch {
                                            pairingRecordStatus = error.localizedDescription
                                        }
                                    }
                                } label: {
                                    Label("Forget on-device pairing file", systemImage: "trash")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.lunaLiquidGlass)
                            }
                        }

                        Button {
                            pairingImporterPresented = true
                        } label: {
                            Label("Import computer-created Lockdown pairing file", systemImage: "lock.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.lunaLiquidGlass)

                        if let pairingRecordStatus {
                            Text(pairingRecordStatus)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }

                        Divider()
                        Text("Paste UDID manually (skip pairing for signing)")
                            .font(.subheadline.weight(.semibold))
                        TextField("iPhone UDID", text: $appleAccount.manualDeviceUDID)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .font(.footnote.monospaced())
                            .textFieldStyle(LunaLiquidGlassTextFieldStyle())
                            .accessibilityLabel("Manual device UDID")
                        HStack {
                            Button {
                                appleAccount.saveManualDeviceUDID()
                            } label: {
                                Label("Save UDID", systemImage: "iphone.badge.checkmark")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.lunaLiquidGlassProminent)
                            .disabled(appleAccount.manualDeviceUDID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            if !appleAccount.manualDeviceUDID.isEmpty {
                                Button(role: .destructive) {
                                    appleAccount.clearManualDeviceUDID()
                                } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                                .buttonStyle(.lunaLiquidGlass)
                            }
                        }
                        Text(appleAccount.manualUDIDStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        if hasStoredPairingRecord {
                            Button(role: .destructive) {
                                Task {
                                    do {
                                        try await SideloadingPairingVault.shared.removeRecord()
                                        await MainActor.run {
                                            hasStoredPairingRecord = false
                                            pairingRecordStatus = "Stored pairing record removed from Keychain."
                                        }
                                    } catch {
                                        await MainActor.run {
                                            pairingRecordStatus = error.localizedDescription
                                        }
                                    }
                                }
                            } label: {
                                Label("Forget pairing record", systemImage: "trash")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.lunaLiquidGlass)
                        }

                        requirement("Wi-Fi and Local Network permission")
                        requirement("Developer Mode")
                    }
                    .padding(.vertical, 6)
                }

                GlassSection(header: "Loopback VPN") {
                    VStack(alignment: .leading, spacing: 10) {

                        Text(loopback.statusText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        Button {
                            Task {
                                do {
                                    _ = try await loopback.prepareConfig()
                                    loopbackError = nil
                                } catch {
                                    loopbackError = error.localizedDescription
                                }
                            }
                        } label: {
                            Label("Prepare WireGuard Loopback profile", systemImage: "doc.badge.gearshape")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.lunaLiquidGlass)

                        Button {
                            UIApplication.shared.open(wireGuardURL)
                        } label: {
                            Label("Get WireGuard for Loopback", systemImage: "network")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.lunaLiquidGlass)

                        if let configURL = loopback.configURL {
                            ShareLink(item: configURL) {
                                Label("Share Pandora-Loopback.conf", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.lunaLiquidGlass)
                        }

                        Button {
                            Task {
                                do {
                                    try await loopback.startServer()
                                    loopbackError = nil
                                } catch {
                                    loopbackError = error.localizedDescription
                                }
                            }
                        } label: {
                            Label("Start Loopback server", systemImage: "network")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.lunaLiquidGlassProminent)

                        Button(role: .destructive) {
                            loopback.stopServer()
                        } label: {
                            Label("Stop Loopback server", systemImage: "stop.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.lunaLiquidGlass)

                        if let loopbackError {
                            Text(loopbackError)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }

                        requirement("WireGuard import")
                        requirement("LocalDevVPN alternative")
                    }
                    .padding(.vertical, 6)
                }

                GlassSection(header: "Native device connection") {
                    VStack(alignment: .leading, spacing: 10) {

                        Text(connection.statusText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        if let tunnelSummary = connection.tunnelSummary {
                            Text("RSD tunnel: \(tunnelSummary)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }

                        Button {
                            Task { await connection.testConnection() }
                        } label: {
                            Label(
                                connection.isConnecting ? "Testing device connection…" : "Test authenticated RSD connection",
                                systemImage: connection.isConnecting ? "hourglass" : "point.3.connected.trianglepath.dotted"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.lunaLiquidGlassProminent)
                        .disabled(connection.isConnecting)

                        Button {
                            ipaImporterPresented = true
                        } label: {
                            Label(connection.isConnecting ? "Installing…" : "Choose IPA to sign and install",
                                  systemImage: connection.isConnecting ? "hourglass" : "arrow.down.app")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.lunaLiquidGlassProminent)
                        .disabled(connection.isConnecting)

                        Text(connection.installStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        Button {
                            Task { await connection.listInstalledApps() }
                        } label: {
                            Label("List installed apps (read-only)", systemImage: "square.grid.2x2")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.lunaLiquidGlass)
                        .disabled(connection.isConnecting)

                        if !connection.installedApps.isEmpty {
                            Text("Installed apps (\(connection.installedApps.count))")
                                .font(.subheadline.weight(.semibold))
                            ForEach(connection.installedApps) { app in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name)
                                        .font(.caption.weight(.medium))
                                    HStack {
                                        Text(app.bundleID)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(app.version ?? "Unknown")
                                    }
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }

                        if !connection.services.isEmpty {
                            Text("Discovered services (\(connection.services.count))")
                                .font(.subheadline.weight(.semibold))
                            ForEach(connection.services) { service in
                                HStack(alignment: .top, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(service.name)
                                            .font(.caption.weight(.medium))
                                        Text(service.usesRemoteXPC ? "Remote XPC" : "TCP service")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(String(service.port))
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }

            }
            .padding(.horizontal)
            .padding(.vertical, 12)
        }
        .lunaPageTitle("Sideloading")
        .lunaSettingsStyle()
        .fileImporter(
            isPresented: $ipaImporterPresented,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task {
                    let hasAccess = url.startAccessingSecurityScopedResource()
                    defer {
                        if hasAccess { url.stopAccessingSecurityScopedResource() }
                    }
                    do {
                        guard url.pathExtension.lowercased() == "ipa" else {
                            throw NSError(domain: "LunaSideloading", code: 1,
                                          userInfo: [NSLocalizedDescriptionKey: "Choose an .ipa file."])
                        }
                        let values = try url.resourceValues(forKeys: [.fileSizeKey])
                        guard let size = values.fileSize, size > 0, size <= 1_500_000_000 else {
                            throw NSError(domain: "LunaSideloading", code: 2,
                                          userInfo: [NSLocalizedDescriptionKey: "The IPA is empty or exceeds the 1.5 GB safety limit."])
                        }
                        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
                        if appleAccount.authenticatedSession != nil, appleAccount.selectedTeam != nil {
                            if connection.deviceUDID == nil,
                               appleAccount.effectiveDeviceUDID(connectionUDID: nil).isEmpty {
                                await connection.listInstalledApps()
                            }
                            await appleAccount.createOrRenewSigningIdentity(
                                deviceUDID: appleAccount.effectiveDeviceUDID(connectionUDID: connection.deviceUDID)
                            )
                        }
                        // Stage the unsigned IPA as the pending cache
                        // before signing/installing (a no-op for
                        // non-Pandora IPAs) and promote it only on a
                        // successful install, so Refresh App can later
                        // re-sign exactly this build.
                        let stagedPendingCache = appleAccount.stagePendingCachedIPA(data: data)
                        let installed: Bool
                        if appleAccount.authenticatedSession != nil, appleAccount.selectedTeam != nil {
                            let signedData = try await appleAccount.signedIPAIfConfigured(data: data)
                            installed = await connection.installIPA(data: signedData)
                        } else {
                            installed = await connection.installIPA(data: data)
                        }
                        if stagedPendingCache {
                            if installed {
                                appleAccount.promotePendingCachedIPA()
                            } else {
                                appleAccount.discardPendingCachedIPA()
                            }
                        }
                    } catch {
                        await MainActor.run { connection.reportInstallStatus(SideloadingAppleAccountService.userFacingAppleMessage(for: error)) }
                    }
                }
            case .failure(let error):
                connection.reportInstallStatus(error.localizedDescription)
            }
        }
        .fileImporter(
            isPresented: $pairingImporterPresented,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task {
                    let hasAccess = url.startAccessingSecurityScopedResource()
                    defer {
                        if hasAccess { url.stopAccessingSecurityScopedResource() }
                    }
                    do {
                        let data = try Data(contentsOf: url)
                        let record = try await SideloadingPairingVault.shared.importRecord(data)
                        await MainActor.run {
                            hasStoredPairingRecord = true
                            pairingRecordStatus = "Validated and securely saved for host \(record.hostIdentifier)."
                        }
                    } catch {
                        await MainActor.run {
                            pairingRecordStatus = error.localizedDescription
                        }
                    }
                }
            case .failure(let error):
                pairingRecordStatus = error.localizedDescription
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.didBecomeActiveNotification
        )) { _ in
            Task { await appleAccount.restorePersistedSession() }
        }
        .onDisappear {
            // An unremembered password must not linger in memory
            // after leaving the page; the session token itself is
            // already persisted in the Keychain.
            if !appleAccount.rememberPassword, !appleAccount.isSigningIn {
                appleAccount.password = ""
            }
        }
        .task {
            await appleAccount.restorePersistedSession()
            await pairingHost.refreshStatus()
            await loopback.begin()
            loopback.refreshStatus()
            do {
                if let record = try await SideloadingPairingVault.shared.loadRecord() {
                    hasStoredPairingRecord = true
                    pairingRecordStatus = "A validated pairing record is stored for host \(record.hostIdentifier)."
                } else {
                    pairingRecordStatus = "No pairing record stored."
                }
            } catch {
                pairingRecordStatus = error.localizedDescription
            }
        }
    }

    private var verificationCodeField: some View {
        VStack(spacing: 8) {
            TextField("6-digit verification code", text: $appleAccount.verificationCode)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .onChange(of: appleAccount.verificationCode) { newValue in
                    // Keep only digits; submit automatically at 6 so a
                    // pasted/autofilled code needs no extra tap.
                    let digits = SideloadingAppleAccountService.extractVerificationCode(from: newValue)
                    if digits != newValue {
                        appleAccount.verificationCode = digits
                    }
                    if digits.count == 6 {
                        appleAccount.submitVerificationCode()
                    }
                }
            Button {
                appleAccount.submitVerificationCode()
            } label: {
                Label("Verify code", systemImage: "checkmark.shield")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.lunaLiquidGlassProminent)
            .disabled(appleAccount.verificationCode.count != 6)
            Button {
                appleAccount.resendVerificationCode()
            } label: {
                Label(appleAccount.isResendingCode ? "Sending a new code…" : "Send a new code",
                      systemImage: "arrow.triangle.2.circlepath")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.lunaLiquidGlass)
            .disabled(appleAccount.isResendingCode)
        }
    }

    private func requirement(_ title: String) -> some View {
        Label(title, systemImage: "checkmark.circle")
            .font(.subheadline.weight(.semibold))
    }
}


/// Presents one consistent, edge-accepted identity on every Apple
/// auth request, whichever session/library issued it.
///
/// Two distinct GrandSlam edge refusals, both before the password
/// is checked, have to be avoided at the same time:
/// - HTTP 503 (HTML page): X-MMe-Client-Info whose OS token is
///   written "<macOS;...>" instead of "<Mac OS X;...>", or whose
///   client token contains "com.apple.dt.Xcode". AnisetteKit's
///   default client-info is exactly the first shape, and it sends
///   it raw on the provisioning POSTs (lookup /
///   midStartProvisioning / midFinishProvisioning) through
///   URLSession.shared — a session Luna does not own, so a
///   protocolClasses entry on the DeveloperPortal session never
///   saw those requests. That bypass is why 503 repeated after
///   the SideSign fork and the per-session protocol landed.
/// - -20970: SRP init (POST /grandslam/GsService2) that does not
///   name its client app via the Xcode identity headers below
///   (note: "com.apple.dt.Xcode" belongs in
///   X-Apple-I-Client-Bundle-Id, NOT inside X-MMe-Client-Info,
///   where the same substring triggers the 503 above).
///
/// MidService provisioning is the exception to the full Xcode
/// identity: known-good clients (real akd; xtool's ADI provider)
/// send start/finishMachineProvisioning with only the anisette
/// headers plus X-Apple-Client-App-Name — no
/// X-Apple-I-Client-Bundle-Id, X-Apple-App-Info, X-Xcode-Version
/// or Connection: close, which belong to the GsService2 SRP/2FA
/// identity. Injecting those on MidService is the one shape
/// deviation from AnisetteKit's own request (besides the
/// client-info spelling and serial fallback), and finish —
/// unlike start, whose empty Request Apple tolerates — answered
/// it with HTTP 200 and a zero-byte body (2027-01-02), so
/// AnisetteKit could not parse ptm/tk. Provisioning therefore
/// keeps the known-good shape; SRP/2FA keep the full identity.
///
/// Coverage is therefore both registrations, for every
/// gsa.apple.com path (SRP init/complete, lookup, provisioning,
/// apptokens, GsService2/validate, /auth/verify/* 2FA
/// verify/resend — not just the two prefixes covered before), plus
/// client-info/serial normalisation on the developer-services
/// hosts SideSign sends the same anisette identity to
/// (fetchAccount/fetchTeams are part of sign-in). Nothing here
/// logs header values or credentials.
final class LunaAppleAuthHeaderProtocol: URLProtocol {
    private static let marker = "LunaAppleAuthHeaderProtocolHandled"
    private var dataTask: URLSessionDataTask?
    private let stateLock = NSLock()
    private var isStopped = false

    /// One shared inner session for every intercepted request.
    /// AnisetteKit provisions through URLSession.shared and
    /// AltStore drives lookup → startMachineProvisioning →
    /// finishMachineProvisioning through a single session, so
    /// cookies/connection state Apple sets at one stage are
    /// presented at the next. The previous fresh ephemeral
    /// session per request discarded that continuity (and any
    /// Set-Cookie from lookup/start) before finish, whose 200
    /// response then was not the expected plist (errorCode=none,
    /// NSCocoaError 3840 on device, twice). A constructed session
    /// is not reached by the global registration above, and the
    /// marker property also stops re-entry, so sharing it cannot
    /// recurse. Cookies live in a private in-process storage (not
    /// HTTPCookieStorage.shared, nothing persisted to disk) and
    /// responses are never cached; SideSign still carries its
    /// session in identity-token headers, not cookies.
    private static let innerSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = HTTPCookieStorage()
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    /// Client-info Luna's anisette identity is provisioned with
    /// (AnisetteKit's default model/OS), in the spelling Apple's
    /// edge accepts. Used only when a GrandSlam request carries
    /// no client-info at all.
    static let defaultClientInfo =
        "<MacBookPro18,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"

    /// Registers with the URL loading system so URLSession.shared
    /// requests (AnisetteKit provisioning, SideSign's remote
    /// anisette provider) are intercepted too. Constructed
    /// sessions do not consult the global registry, so the
    /// DeveloperPortal session still lists this class first in
    /// its configuration's protocolClasses. Idempotent and
    /// thread-safe via static initialisation; call it before any
    /// sign-in work can start.
    static func registerGloballyOnce() {
        _ = globalRegistration
    }

    private static let globalRegistration: Void = {
        _ = URLProtocol.registerClass(LunaAppleAuthHeaderProtocol.self)
    }()

    /// Rewrites a client-info string into the form Apple's edge
    /// accepts, preserving the model/OS version/build it carries:
    /// "<macOS;26.6;25F84>" becomes "<Mac OS X;26.6;25F84>", and a
    /// blocked "(com.apple.dt.Xcode/<version>)" client token
    /// becomes "(com.apple.akd/1.0)" — akd is the daemon that
    /// makes these requests on a real Mac. An empty value yields
    /// the default identity above.
    static func normalizedClientInfo(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultClientInfo }
        var normalized = trimmed.replacingOccurrences(
            of: #"(?i)<\s*macOS\s*;"#,
            with: "<Mac OS X;",
            options: .regularExpression
        )
        normalized = normalized.replacingOccurrences(
            of: #"(?i)<\s*macOS\s+"#,
            with: "<Mac OS X;",
            options: .regularExpression
        )
        normalized = normalized.replacingOccurrences(
            of: #"(?i)com\.apple\.dt\.Xcode(?:/[0-9][0-9A-Za-z.\-]*)?"#,
            with: "com.apple.akd/1.0",
            options: .regularExpression
        )
        return normalized
    }

    private enum Tier {
        /// gsa.apple.com: full Xcode client-app identity.
        case grandSlam
        /// Developer-services hosts: normalise the anisette
        /// identity they already carry, add nothing new.
        case developerServices
    }

    private static func tier(for url: URL) -> Tier? {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return nil }
        switch host {
        case "gsa.apple.com":
            return .grandSlam
        case "developerservices2.apple.com" where url.path.hasPrefix("/services/"):
            return .developerServices
        case "developer.apple.com" where url.path.hasPrefix("/services-account/"):
            return .developerServices
        default:
            return nil
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard URLProtocol.property(forKey: marker, in: request) == nil,
              let url = request.url else { return false }
        return tier(for: url) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    /// Confirms the app identity is present in GrandSlam's plist cpd,
    /// not merely in HTTP headers. Log only the expected fixed value.
    private static func hasXcodeClientAppPayload(in request: URLRequest) -> Bool {
        guard let body = request.httpBody,
              let propertyList = try? PropertyListSerialization.propertyList(
                from: body, options: [], format: nil
              ),
              let root = propertyList as? [String: Any],
              let requestPayload = root["Request"] as? [String: Any],
              let clientPayload = requestPayload["cpd"] as? [String: Any] else {
            return false
        }
        return clientPayload["capp"] as? String == "Xcode"
    }

    /// GrandSlam plist status is safe to log as a numeric code; never log
    /// the response body, account identifiers, tokens, or server messages.
    private static func grandSlamErrorCode(in data: Data?) -> Int? {
        guard let data,
              let propertyList = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
              ),
              let root = propertyList as? [String: Any] else {
            return nil
        }
        let response = root["Response"] as? [String: Any] ?? root
        let status = response["Status"] as? [String: Any] ?? response
        if let code = status["ec"] as? Int { return code }
        if let code = status["ec"] as? String { return Int(code) }
        return nil
    }

    /// Shape-only classification of a GrandSlam response body for
    /// diagnostics: kind, byte count and dictionary key names.
    /// Never logs values, so no token/identifier can leak. This is
    /// what distinguishes the finishMachineProvisioning failure
    /// modes next device test: empty vs HTML vs JSON vs gzip vs a
    /// plist whose Response keys changed.
    private static func responseShapeDescription(data: Data?,
                                                 response: URLResponse?) -> String {
        let http = response as? HTTPURLResponse
        let contentType = http?.value(forHTTPHeaderField: "Content-Type") ?? "none"
        let contentEncoding = http?.value(forHTTPHeaderField: "Content-Encoding") ?? "none"
        guard let data, !data.isEmpty else {
            return "bodyBytes=0 bodyKind=empty contentType=\(contentType) contentEncoding=\(contentEncoding) topKeys=none responseKeys=none"
        }
        let prefix = [UInt8](data.prefix(16))
        let kind: String
        if prefix.starts(with: [0x1F, 0x8B]) {
            kind = "gzip"
        } else if data.starts(with: Data("bplist00".utf8)) {
            kind = "binaryPlist"
        } else {
            let head = String(decoding: data.prefix(256), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if head.hasPrefix("<?xml") || head.hasPrefix("<plist") {
                kind = "xmlPlist"
            } else if head.hasPrefix("<!doctype") || head.hasPrefix("<html") {
                kind = "html"
            } else if head.hasPrefix("{") || head.hasPrefix("[") {
                kind = "json"
            } else {
                kind = "other"
            }
        }
        func safeKeys(_ dictionary: [String: Any]?) -> String {
            guard let dictionary else { return "none" }
            let keys = dictionary.keys
                .filter { key in
                    key.count <= 32 && key.allSatisfy {
                        $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_"
                    }
                }
                .sorted()
                .prefix(12)
            return keys.isEmpty ? "none" : keys.joined(separator: ",")
        }
        var topKeys = "none"
        var responseKeys = "none"
        if let root = (try? PropertyListSerialization.propertyList(
            from: data, options: [], format: nil
        )) as? [String: Any] {
            topKeys = safeKeys(root)
            responseKeys = safeKeys(root["Response"] as? [String: Any])
        } else if let root = (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any] {
            topKeys = safeKeys(root)
            responseKeys = safeKeys(root["Response"] as? [String: Any])
        }
        return "bodyBytes=\(data.count) bodyKind=\(kind) contentType=\(contentType) contentEncoding=\(contentEncoding) topKeys=\(topKeys) responseKeys=\(responseKeys)"
    }

    /// Shape-only presence flags for the provisioning keys, so a
    /// device log proves spim/ptm/tk arrived without ever logging
    /// a value.
    private static func provisioningKeyPresence(
        in data: Data?
    ) -> (spim: Bool, ptm: Bool, tk: Bool) {
        guard let data, !data.isEmpty,
              let root = (try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
              )) as? [String: Any],
              let response = root["Response"] as? [String: Any] else {
            return (false, false, false)
        }
        return (response["spim"] != nil,
                response["ptm"] != nil,
                response["tk"] != nil)
    }

    /// True when the reconstructed request plist carries a cpim
    /// (shape only, never the value): distinguishes a body-loss
    /// finish POST — which Apple answers with an empty 200 —
    /// from Apple refusing a well-formed one.
    private static func requestCarriesCpim(in body: Data?) -> Bool {
        guard let body,
              let root = (try? PropertyListSerialization.propertyList(
                from: body, options: [], format: nil
              )) as? [String: Any],
              let requestPayload = root["Request"] as? [String: Any] else {
            return false
        }
        return requestPayload["cpim"] != nil
    }

    /// Normalises a MidService provisioning response into the XML
    /// plist shape AnisetteKit's fetchSpim/fetchPtmTk parse:
    /// `{Response: {spim|ptm|tk: <base64 string>, …}}` (the shape
    /// AltStore's EndMessage/StartMessage decode too). Apple's
    /// documented shape is already that, so a conforming body is
    /// returned byte-for-byte untouched. Only two drift shapes are
    /// repaired, and only when the provisioning keys are actually
    /// present: the same dictionary delivered as JSON, or
    /// spim/ptm/tk delivered as plist `<data>` instead of base64
    /// `<string>` (AnisetteKit requires String, so `<data>` fails
    /// its guard). Anything else (HTML, empty, error plist
    /// without provisioning keys) passes through unchanged so the
    /// caller's own error handling and the shape log above see
    /// exactly what Apple sent. Values are never logged.
    private static func normalizedProvisioningBody(_ data: Data?,
                                                   path: String) -> (data: Data?, changed: Bool) {
        guard let data, !data.isEmpty,
              path.hasSuffix("/startMachineProvisioning")
                || path.hasSuffix("/finishMachineProvisioning") else {
            return (data, false)
        }
        let provisioningKeys = ["spim", "ptm", "tk"]
        func repaired(_ root: [String: Any]) -> [String: Any]? {
            var root = root
            var response = root["Response"] as? [String: Any] ?? [:]
            if response.isEmpty {
                // Keys at top level with no Response wrapper.
                for key in provisioningKeys where root[key] != nil {
                    response[key] = root[key]
                }
            }
            guard provisioningKeys.contains(where: { response[$0] != nil }) else {
                return nil
            }
            var changed = root["Response"] == nil
            for key in provisioningKeys {
                if let bytes = response[key] as? Data {
                    response[key] = bytes.base64EncodedString()
                    changed = true
                }
            }
            guard changed else { return nil }
            root["Response"] = response
            return root
        }
        if let root = (try? PropertyListSerialization.propertyList(
            from: data, options: [], format: nil
        )) as? [String: Any] {
            guard let fixed = repaired(root),
                  let body = try? PropertyListSerialization.data(
                    fromPropertyList: fixed, format: .xml, options: 0
                  ) else {
                return (data, false)
            }
            return (body, true)
        }
        if let root = (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any] {
            // JSON with provisioning keys already as strings still
            // needs converting: AnisetteKit parses plist only.
            var jsonRoot: [String: Any]? = repaired(root)
            if jsonRoot == nil {
                var candidate = root
                if candidate["Response"] == nil {
                    var response: [String: Any] = [:]
                    for key in provisioningKeys where candidate[key] != nil {
                        response[key] = candidate[key]
                    }
                    if !response.isEmpty {
                        candidate["Response"] = response
                    }
                }
                if let response = candidate["Response"] as? [String: Any],
                   provisioningKeys.contains(where: { response[$0] is String }) {
                    jsonRoot = candidate
                }
            }
            if let fixed = jsonRoot,
               JSONSerialization.isValidJSONObject(fixed),
               let body = try? PropertyListSerialization.data(
                fromPropertyList: fixed, format: .xml, options: 0
               ) {
                return (body, true)
            }
        }
        return (data, false)
    }

    /// The inner session already decompresses the body it hands
    /// us; delivering Apple's original Content-Encoding /
    /// Content-Length headers alongside the decompressed bytes
    /// invites the client session to decode or truncate a second
    /// time. Strip exactly those two headers, preserving status
    /// and every other header (AnisetteKit reads
    /// X-Apple-I-MD-RINFO from the response).
    private static func sanitizedResponse(_ response: URLResponse?,
                                          bodyByteCount: Int) -> URLResponse? {
        guard let http = response as? HTTPURLResponse,
              let url = http.url else { return response }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            guard let name = key as? String,
                  let text = value as? String else { continue }
            let lowercased = name.lowercased()
            if lowercased == "content-encoding"
                || lowercased == "content-length" {
                continue
            }
            headers[name] = text
        }
        headers["Content-Length"] = String(bodyByteCount)
        return HTTPURLResponse(url: url, statusCode: http.statusCode,
                               httpVersion: "HTTP/1.1",
                               headerFields: headers) ?? response
    }

    /// Inside a URLProtocol the caller's body arrives as
    /// httpBodyStream with httpBody == nil (URLSession converts
    /// it before the protocol sees the request). Reading only
    /// httpBody therefore always saw no body: the capp diagnostic
    /// logged false regardless of what SideSign sent, the
    /// 0cae972 capp injection never ran, and forwarding the
    /// mutable copy without reconstructing the body risked
    /// sending an empty plist — GrandSlam then names no client
    /// app and answers -20970 before checking the password
    /// (repeat, 2027-01-01 22:03). Drain the stream once and
    /// reattach it as httpBody so the exact bytes SideSign built
    /// (cpd.capp, SRP values, anisette fields) reach Apple.
    private static func reconstructedBody(from request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read > 0 {
                data.append(buffer, count: read)
            } else {
                break
            }
        }
        return data.isEmpty ? nil : data
    }

    /// GrandSlam operation name (init/complete/apptokens) is a
    /// fixed protocol word, safe to log; never log values.
    private static func grandSlamOperation(in body: Data?) -> String {
        guard let body,
              let propertyList = try? PropertyListSerialization.propertyList(
                from: body, options: [], format: nil
              ),
              let root = propertyList as? [String: Any],
              let requestPayload = root["Request"] as? [String: Any],
              let operation = requestPayload["o"] as? String,
              ["init", "complete", "apptokens"].contains(operation) else {
            return "none"
        }
        return operation
    }

    /// Request-side shape-only diagnostics for the next -20970
    /// log: which anisette/identity headers are present, the cpd
    /// key names, client-info shape flags and the serial class.
    /// Booleans/key names only — never a header value, token,
    /// device id or credential. The 2027-01-02 -20970 log quoted
    /// only the response line, so what was actually sent could
    /// not be proven from it; this line proves it.
    private static func requestShapeDescription(for request: NSMutableURLRequest) -> String {
        func present(_ header: String) -> Bool {
            request.value(forHTTPHeaderField: header) != nil
        }
        let info = request.value(forHTTPHeaderField: "X-MMe-Client-Info") ?? ""
        let serial = request.value(forHTTPHeaderField: "X-Apple-I-SRL-NO") ?? ""
        let serialClass: String
        switch serial {
        case "": serialClass = "missing"
        case "0": serialClass = "zero"
        case "C02000000000": serialClass = "banned"
        case "C02000010000": serialClass = "current"
        default: serialClass = "other\(serial.count)"
        }
        var cpdKeys = "none"
        var requestKeys = "none"
        if let body = request.httpBody,
           let root = (try? PropertyListSerialization.propertyList(
               from: body, options: [], format: nil
           )) as? [String: Any],
           let payload = root["Request"] as? [String: Any] {
            requestKeys = payload.keys.sorted().joined(separator: ",")
            if let cpd = payload["cpd"] as? [String: Any] {
                cpdKeys = cpd.keys.sorted().joined(separator: ",")
            }
        }
        let accept = request.value(forHTTPHeaderField: "Accept") ?? "none"
        return "md=\(present("X-Apple-I-MD")) mdm=\(present("X-Apple-I-MD-M")) rinfo=\(present("X-Apple-I-MD-RINFO")) lu=\(present("X-Apple-I-MD-LU")) deviceId=\(present("X-Mme-Device-Id")) clientTime=\(present("X-Apple-I-Client-Time")) locale=\(present("X-Apple-Locale")) serialClass=\(serialClass) clientInfoMacOSX=\(info.contains("<Mac OS X;")) clientInfoMacOS=\(info.contains("<macOS;")) clientInfoXcodeToken=\(info.contains("com.apple.dt.Xcode")) clientInfoAuthKit=\(info.contains("com.apple.AuthKit")) acceptPlist=\(accept.contains("plist")) userAgent=\(present("User-Agent")) requestKeys=\(requestKeys) cpdKeys=\(cpdKeys)"
    }

    override func startLoading() {
        guard let url = request.url, let tier = Self.tier(for: url),
              let mutable = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        // The marker (a request property, never sent on the wire)
        // stops the inner session's request re-entering here.
        URLProtocol.setProperty(true, forKey: Self.marker, in: mutable)
        // Reattach the body for BOTH tiers before anything reads
        // or forwards it (developer-services POSTs — fetchTeams,
        // fetchAccount, certificate/profile — had the same
        // body-loss exposure). GETs stay bodyless.
        // httpBody and httpBodyStream replace each other, so the
        // drained stream is cleared BEFORE the body is attached;
        // clearing it afterwards risks discarding the body just
        // reconstructed and forwarding an empty POST — which is
        // exactly what finishMachineProvisioning answers with a
        // zero-byte 200 (no cpim to process), while
        // startMachineProvisioning tolerates it because its
        // Request is empty anyway.
        let callerHadBody = request.httpBody != nil
            || request.httpBodyStream != nil
        if mutable.httpBody == nil,
           let body = Self.reconstructedBody(from: request) {
            mutable.httpBodyStream = nil
            mutable.httpBody = body
            mutable.setValue(String(body.count),
                             forHTTPHeaderField: "Content-Length")
        }
        if callerHadBody, mutable.httpBody?.isEmpty ?? true {
            // Never forward a bodyless copy of a POST that had a
            // body: fail locally with a typed error the sign-in
            // loop can retry as a whole exchange, instead of
            // eliciting Apple's empty 200 and a raw plist-parse
            // error from AnisetteKit.
            Logger.shared.breadcrumb(
                "AppleAuth: GrandSlam request body reconstruction failed method=\(mutable.httpMethod ?? "GET") path=\(url.path)"
            )
            client?.urlProtocol(self, didFailWithError: NSError(
                domain: "LunaAppleAuth", code: 2002,
                userInfo: [NSLocalizedDescriptionKey:
                    "Apple request body could not be reconstructed."]
            ))
            return
        }
        let serial = mutable.value(forHTTPHeaderField: "X-Apple-I-SRL-NO")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if serial == nil {
            if tier == .grandSlam {
                mutable.setValue("C02000010000", forHTTPHeaderField: "X-Apple-I-SRL-NO")
            }
        } else if serial!.isEmpty || serial == "0" || serial == "C02000000000" {
            // Banned since 2027-01-01 (-20970 at SRP init): a
            // stored identity provisioned with the old fallback
            // must never present it again.
            mutable.setValue("C02000010000", forHTTPHeaderField: "X-Apple-I-SRL-NO")
        }
        let isMidServiceProvisioning =
            url.path == "/grandslam/MidService/startMachineProvisioning"
            || url.path == "/grandslam/MidService/finishMachineProvisioning"
        if tier == .grandSlam {
            mutable.setValue("Xcode", forHTTPHeaderField: "X-Apple-Client-App-Name")
            if isMidServiceProvisioning {
                // Known-good provisioning shape (see class doc):
                // anisette headers + app name only. Strip the
                // SRP/2FA Xcode identity even if a caller or a
                // session default added it.
                mutable.setValue(nil, forHTTPHeaderField: "X-Apple-I-Client-Bundle-Id")
                mutable.setValue(nil, forHTTPHeaderField: "X-Apple-App-Info")
                mutable.setValue(nil, forHTTPHeaderField: "X-Xcode-Version")
                mutable.setValue(nil, forHTTPHeaderField: "Connection")
                if mutable.value(forHTTPHeaderField: "Content-Type") == nil {
                    mutable.setValue("text/x-xml-plist",
                                     forHTTPHeaderField: "Content-Type")
                }
            } else {
                mutable.setValue("com.apple.dt.Xcode", forHTTPHeaderField: "X-Apple-I-Client-Bundle-Id")
                mutable.setValue("com.apple.gs.xcode.auth", forHTTPHeaderField: "X-Apple-App-Info")
                mutable.setValue("26.0", forHTTPHeaderField: "X-Xcode-Version")
                mutable.setValue("close", forHTTPHeaderField: "Connection")
            }
        }
        if let info = mutable.value(forHTTPHeaderField: "X-MMe-Client-Info") {
            mutable.setValue(Self.normalizedClientInfo(info),
                             forHTTPHeaderField: "X-MMe-Client-Info")
        } else if tier == .grandSlam {
            mutable.setValue(Self.defaultClientInfo,
                             forHTTPHeaderField: "X-MMe-Client-Info")
        }
        if tier == .grandSlam {
            // Apple's current GrandSlam edge requires the client-app
            // identity in BOTH the HTTP headers and Request.cpd.capp.
            // The pinned SideSign already sends capp="Xcode"; this
            // is a backstop scoped to GsService2 (init/complete/
            // apptokens) only, preserving every other cpd key.
            // Lookup/provisioning/2FA bodies have no cpd and must
            // not gain one. Now that the body is reconstructed
            // above, this actually runs (0cae972 read httpBody
            // directly and was a no-op inside URLProtocol).
            if url.path == "/grandslam/GsService2",
               let body = mutable.httpBody {
                var format = PropertyListSerialization.PropertyListFormat.binary
                if var root = (try? PropertyListSerialization.propertyList(
                    from: body, options: [], format: &format
                )) as? [String: Any],
                   var requestPayload = root["Request"] as? [String: Any] {
                    var clientPayload = requestPayload["cpd"] as? [String: Any] ?? [:]
                    if clientPayload["capp"] as? String != "Xcode" {
                        clientPayload["capp"] = "Xcode"
                        requestPayload["cpd"] = clientPayload
                        root["Request"] = requestPayload
                        if let updatedBody = try? PropertyListSerialization.data(
                            fromPropertyList: root, format: format, options: 0
                        ) {
                            mutable.httpBody = updatedBody
                            mutable.setValue(String(updatedBody.count),
                                             forHTTPHeaderField: "Content-Length")
                        }
                    }
                }
            }
            // Record only presence/shape flags, never header contents,
            // credentials, cookies, or request bodies. This lets a
            // -20970 report distinguish an interception gap from an
            // Apple-side rejection after the identity was attached.
            let hasClientInfo = mutable.value(forHTTPHeaderField: "X-MMe-Client-Info") != nil
            let hasSerial = mutable.value(forHTTPHeaderField: "X-Apple-I-SRL-NO") != nil
            let hasXcodeCapp = Self.hasXcodeClientAppPayload(in: mutable as URLRequest)
            // Fresh cookie state for each provisioning exchange:
            // the shared inner session keeps continuity WITHIN
            // lookup -> start -> finish, but cookies left by a
            // previous failed exchange (or SRP) must not be
            // presented to the next one. Lookup is where every
            // exchange begins; anisette identity travels in
            // headers, not cookies, so clearing here is safe.
            var cookiesCleared = 0
            if url.path == "/grandslam/GsService2/lookup",
               let storage = Self.innerSession.configuration.httpCookieStorage,
               let cookies = storage.cookies(for: url) {
                cookiesCleared = cookies.count
                for cookie in cookies { storage.deleteCookie(cookie) }
            }
            // Known-good GsService2 shape declares plist in
            // Accept as well as Content-Type; add it only when
            // the caller sent none, never overwrite SideSign's.
            if url.path == "/grandslam/GsService2",
               mutable.value(forHTTPHeaderField: "Accept") == nil {
                mutable.setValue("text/x-xml-plist", forHTTPHeaderField: "Accept")
            }
            Logger.shared.breadcrumb(
                "AppleAuth: GrandSlam request intercepted method=\(mutable.httpMethod ?? "GET") path=\(url.path) operation=\(Self.grandSlamOperation(in: mutable.httpBody)) bodyBytes=\(mutable.httpBody?.count ?? 0) provisioning=\(isMidServiceProvisioning) cpim=\(Self.requestCarriesCpim(in: mutable.httpBody)) contentTypePlist=\(mutable.value(forHTTPHeaderField: "Content-Type") == "text/x-xml-plist") cookiesCleared=\(cookiesCleared) clientApp=\(mutable.value(forHTTPHeaderField: "X-Apple-Client-App-Name") == "Xcode") bundleID=\(mutable.value(forHTTPHeaderField: "X-Apple-I-Client-Bundle-Id") == "com.apple.dt.Xcode") appInfo=\(mutable.value(forHTTPHeaderField: "X-Apple-App-Info") == "com.apple.gs.xcode.auth") xcodeVersion=\(mutable.value(forHTTPHeaderField: "X-Xcode-Version") != nil) clientInfo=\(hasClientInfo) serial=\(hasSerial) cappXcode=\(hasXcodeCapp) \(Self.requestShapeDescription(for: mutable))"
            )
        }
        // Accept-Encoding is deliberately left to CFNetwork, as
        // in AnisetteKit un-intercepted and every known-good
        // client. Forcing "identity" (907d4d5) was a shape
        // deviation on the very exchange that then answered
        // finishMachineProvisioning with a zero-byte 200; the
        // inner session decompresses whatever Apple sends and
        // sanitizedResponse strips Content-Encoding/Length
        // before the client session sees the bytes, so the
        // re-decode concern identity was meant to address is
        // already handled there.
        // Shared inner session (see innerSession above): cookie
        // and connection continuity across lookup/start/finish
        // and SRP init/complete, as the un-intercepted
        // URLSession.shared flow AnisetteKit was written against.
        dataTask = Self.innerSession.dataTask(with: mutable as URLRequest) { [weak self] data, response, error in
            guard let self else { return }
            self.stateLock.lock()
            let stopped = self.isStopped
            self.stateLock.unlock()
            guard !stopped else { return }
            if let error {
                self.client?.urlProtocol(self, didFailWithError: error)
                return
            }
            let normalized = tier == .grandSlam
                ? Self.normalizedProvisioningBody(data, path: url.path)
                : (data: data, changed: false)
            if tier == .grandSlam {
                let httpStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
                let responseCode = Self.grandSlamErrorCode(in: data).map(String.init) ?? "none"
                let keys = Self.provisioningKeyPresence(in: data)
                Logger.shared.breadcrumb(
                    "AppleAuth: GrandSlam response method=\(self.request.httpMethod ?? "GET") path=\(url.path) httpStatus=\(httpStatus) errorCode=\(responseCode) \(Self.responseShapeDescription(data: data, response: response)) spim=\(keys.spim) ptm=\(keys.ptm) tk=\(keys.tk) normalized=\(normalized.changed)"
                )
                // HTTP 200 with a zero-byte body on lookup/start/
                // finish is Apple refusing the exchange without a
                // plist (2027-01-02 finish log). Handing the empty
                // body to AnisetteKit surfaces raw NSCocoaError
                // 3840 ("data couldn't be read... correct
                // format") and loses the failure class. Convert
                // it to a typed error instead: AnisetteKit's
                // failover then retries the WHOLE exchange
                // (fresh lookup/spim/cpim, never a replayed cpim)
                // on the next server, and signIn caps the total
                // attempts for this class with backoff.
                let isProvisioningExchangePath = isMidServiceProvisioning
                    || url.path == "/grandslam/GsService2/lookup"
                if isProvisioningExchangePath, httpStatus == 200,
                   data?.isEmpty ?? true {
                    self.client?.urlProtocol(self, didFailWithError: NSError(
                        domain: "LunaAppleAuth", code: 2001,
                        userInfo: [NSLocalizedDescriptionKey:
                            "Apple returned an empty provisioning response."]
                    ))
                    return
                }
            }
            if let response = Self.sanitizedResponse(
                response, bodyByteCount: normalized.data?.count ?? 0
            ) {
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            if let data = normalized.data {
                self.client?.urlProtocol(self, didLoad: data)
            }
            self.client?.urlProtocolDidFinishLoading(self)
        }
        dataTask?.resume()
    }

    override func stopLoading() {
        stateLock.lock()
        isStopped = true
        stateLock.unlock()
        // Cancel only this request: the inner session is shared
        // across auth stages and must outlive any single one.
        dataTask?.cancel()
        dataTask = nil
    }
}
