# Luna Sideloading — implementation status

This is an independent GPL-3.0 Luna implementation. Sideloading settings contain only Luna's native flow: Apple Account sign-in/signing, pairing (including manual UDID for registration), the Loopback VPN, and in-app updating.

## Native pre-signed IPA installation

The native installer now has both transport paths. On iOS 27+, Luna uploads the selected IPA through AFC over the authenticated CDTunnel/RSD session and asks `com.apple.mobile.installation_proxy` to install it. On iOS 17–26, Luna authenticates the imported classic Lockdown record, opens AFC, stages the IPA in `PublicStaging`, and invokes `installation_proxy` through a separate authenticated Lockdown service session. Both paths check the active Loopback route, require a saved pairing identity, limit imports to 1.5 GB, apply operation timeouts, and report device-side errors. The classic Lockdown path uses a fresh TLS session per service connection and removes its staged IPA after installation (best effort).

This operation installs an IPA that is already correctly signed for the target
device. It does **not** create an Apple signing certificate, authenticate an
Apple Account, request a provisioning profile, re-sign nested frameworks, or
renew an expired profile. Those signing/provisioning steps are handled by the
Apple Account flow in Sideloading settings. An unsigned build is expected to be rejected by iOS;
the native installer must not imply otherwise.

The classic Lockdown install path is now implemented in code, but still needs a successful iOS CI build and physical-device validation. Certificate/profile renewal is implemented in-app (create/renew signing identity, expiry status and a reminder a day before expiry); fully automatic background refresh is not.
Physical-device validation is required before treating the RSD install path as
production-ready.

## Available now

- On iOS 27+, create a pairing file directly on the iPhone using the device-initiated RemotePairing host flow. Luna advertises itself over Bonjour, receives the pairing connection from iOS Settings, displays the setup code in a WidgetKit Live Activity on the Lock Screen/Dynamic Island (with a notification fallback), and stores the resulting RemotePairing file and host identity in the device-only Keychain.
- On iOS 17–26, import a computer-generated classic Lockdown pairing record; this is a separate legacy format and does not provide the iOS 27 self-pairing protocol.

## In-app auto-update (preserved)

- The update checker (`GitHubReleaseChecker` in `Luna/Extensions/Bundle.swift`) queries the Skyler `luna-sideload-latest` stable release by tag, reads the `Version: x.y.z` line the IPA workflow stamps into the release notes, and compares it with the marketing version stamped into the installed IPA. It falls back to GitHub's designated latest release if that tag is unavailable. Checks are single-flight, use ETag conditional requests (304s do not burn the unauthenticated GitHub rate limit), retry once on transient failures, and only a completed check earns the 6-hour auto-check interval (failures retry in about an hour). Manual checks report up-to-date/update-available/failure in Settings.
- Update Luna (`updateLunaFromLatestBuild`) fetches the `.sha256` sidecar first (fail fast), then downloads the stable `Luna-latest-unsigned.ipa` asset with progress and resume-on-drop (up to 3 attempts), verifies the checksum, re-signs locally with the configured Apple Account/team, and installs in place over the paired connection, preserving the app container and data. The IPA workflow uploads assets before stamping the new `Version:`/`Commit:`/`SHA256:` notes, so the checker never advertises a build that is not downloadable yet.
- Signing expiry: the Sideloading screen shows certificate/profile days left and schedules a local reminder a day before expiry; free-team signing lasts 7 days, so update before then.
- `source.json` / `side-store/alt-source.json` point at Skyler (bundle ID `app.Eclipse.Soupy` kept); the SideStore website workflow fills in version entries at publish time.

The stable public release asset is published only after the PR is merged and the manual unsigned-IPA workflow succeeds on the default branch:
- Release tag: `luna-sideload-latest`
- IPA: `Luna-latest-unsigned.ipa`
- Checksum: `Luna-latest-unsigned.ipa.sha256`
- URL: `https://github.com/lidiadrac4-coder/Skyler/releases/download/luna-sideload-latest/Luna-latest-unsigned.ipa`

## Apple Account sign-in and server errors

Native Apple sign-in is Swift-side only: `SideloadingAppleAccountService` in `SideloadingSettingsView.swift` fetches anisette data (server list from the unpinned `SideStore/anisette-servers` `main` branch; entries are now filtered to well-formed, de-duplicated HTTPS URLs before use) and calls the pinned SideSign fork (olivame/SideSign `8f215475`, which already includes GrandSlam client-app identity headers and `capp: Xcode` to address Apple's late-Dec-2026 -20970 rejection) `DeveloperPortal.authenticate` / `fetchTeams`. The app now also passes the non-zero serial fallback (`C02000000000`) into anisette failover before ADI provisioning; applying it only to returned `AnisetteData` is too late for provisioning-time GrandSlam lookup. Error `-20970` is an app/request-identity rejection, not an anisette device-identity mismatch, so it no longer triggers device-identity rotation. The Rust core (`luna-sideloading-core`) contains no Apple authentication, GSA, anisette or HTTP code at all — it is pairing/RSD/Lockdown/WireGuard transport only — so Apple server errors cannot be fixed there, and the HTTP status/headers of the GSA response are not exposed across the SideSign API boundary.

Apple (or an anisette provider) occasionally answers with an HTML 5xx page (e.g. `503 Service Temporarily Unavailable`) instead of the expected plist; SideSign embeds that body in its error description (`Invalid server response: unparseable format <html>…`). Luna now detects HTML/unparseable/5xx and transient URL-loading failures, retries sign-in up to 3 attempts total with 2s/5s backoff, and shows a plain message stating Apple rejected the request before checking the password (not a wrong-password error) instead of raw HTML. The same sanitiser guards the signing-identity, self-update, two-factor and IPA-import error surfaces in that file. Automatic retry stops once a two-factor code has been requested, so credentials are not re-submitted mid-verification; after that point the user retries manually. GrandSlam -29004 ("possible environment mismatch", seen after the 503 fix) is Apple refusing the provisioned anisette device identity at SRP init, before the password is checked; most new identities are currently refused and a refused identity is never accepted later, so Luna now provisions a fresh identity (new identifier, no ADI blob, rotated anisette server) and retries up to 20 attempts, persisting the identifier/ADI blob only after Apple accepts it. Pairing: the host now presents its stable identifier as peerInfo identifier/UDID (empty identity paired but was kept out of iOS's paired-computers list), the stored host identity (identifier/keys/altIRK) is reused across attempts and persisted before running, status stays 'not paired' until pair-setup/pair-verify returns a peer (altIRK or peer UDID — not both are always present; requiring both, and checking an untouched pairing-file clone in the Rust host loop, falsely reported pairing-incomplete while iOS Settings listed Luna as paired), and a previously paired record is restored if a re-pair fails. -22410/-45061 are the same identity refusal as -29004 (stale ADI/device-id mismatch): fresh-identity retry applies only before a verification code is requested; once Apple sends a code the identity is persisted immediately so the code session is not orphaned, and the code is submitted once, ASCII digits only. A genuine Apple-side 503 still depends on Apple recovering — Luna can only retry and explain it. HTTP 434 on code entry: SideSign sends the Xcode client-app identity headers on GrandSlam SRP requests but omits them on its 2FA verify/resend requests, so Apple refuses the verify request itself (correct code reported wrong). Luna injects those headers (plus client-info/serial normalisation) via a URLProtocol scoped to gsa.apple.com auth-verify/validate endpoints, extracts #-marked domain-bound pasted codes, and offers "Send a new code" which re-issues delivery inside the same SideSign 2FA session (same dsid/idms token + anisette identity, 30s cooldown) with no password re-entry. Pairing: the host identifier was deterministic (UUIDv3 of "Luna", same for every install/failed attempt) and was also sent as peer UDID; now unique per install (old deterministic unpaired records rotate once, then persist), UDID empty, per-attempt clean pairing-file copy, and transient/probe connections no longer kill the pairing loop. Self-update no longer requires sign-in/team before downloading: version is compared for display only (same-version reinstall refreshes signing), IPA+checksum download first, team required only to sign/install; the release checker's bare-304-without-cache case refetches instead of failing.

## Native on-device pairing

On iOS 27+, Luna now implements the device-initiated RemotePairing host path:

1. Generate or load Luna's persistent Ed25519 RemotePairing host identity and host altIRK.
2. Open a dual-stack local TCP listener and advertise `_remotepairing-pairable-host._tcp` through Bonjour with the protocol TXT records.
3. In iOS Settings, open Privacy & Security → Developer Mode → Pair with Luna. iOS initiates the RemotePairing connection to Luna.
4. Luna performs the RemotePairing handshake and SRP pair-setup. The six-digit setup code is sent through a local notification while Settings is in front. The host keeps silent audio active, waits up to 30 seconds for the PIN request and up to five minutes for entry, and retries up to five rejected codes. As in SideInstaller's notification fallback, Luna does not yet include a dedicated Live Activity widget extension.
5. Success is reported when iOS returns a peer from pair-setup/pair-verify with altIRK or a non-empty peer UDID as evidence (Rust and Swift both verify; either may be absent, especially on pair-verify with an already-trusted host); a prepared-but-unpaired host identity is reported as not paired, matching iOS Settings. On success, Luna stores the RemotePairing plist, host altIRK and peer name/model/UDID in the device-only Keychain. Re-pairing reuses the saved host identity rather than silently replacing it.

This route does not require a computer, another phone, a pre-existing pairing file or a VPN just to create the pairing file. It requires iOS 27+, Wi-Fi/local network access, Local Network permission, Developer Mode and permission for Luna's pairing-code notification. The pairing host uses the MIT-licensed upstream `idevice` crate at the pinned revision in `luna-sideloading-core/Cargo.toml`; Luna's Swift UI, Bonjour listener, C ABI bridge and Keychain storage are independent GPL-3.0 Luna code. SideInstaller source code is not copied or linked.

On iOS 17–26, this device-initiated flow is not available. Luna retains the separate classic Lockdown pairing-file importer for a computer-generated record. A classic Lockdown file and an iOS 27 RemotePairing file are not interchangeable.

**Important:** the on-device pairing host, Live Activity, authenticated RemotePairing → TLS-PSK → CDTunnel → software TCP adapter → RSD service discovery, and a read-only installation_proxy app-inventory attempt are implemented in code. They still require a successful full iOS build and physical-device validation. Apple sign-in, signing/provisioning, installation and in-app self-update are implemented in code (see above) but still need physical-device validation; fully automatic background refresh is not implemented.

## Native Loopback VPN foundation

Luna now creates a per-installation WireGuard identity with CryptoKit and stores the private keys in the device-only Keychain. The exported `Luna-Loopback.conf` profile routes only `10.7.0.1/32` through the local endpoint `127.0.0.1:51820`, using client address `10.7.0.10/24`. The app runs an independent BoringTun 0.7.1 userspace responder and reflects only the expected IPv4 loopback packets. If UDP port 51820 is already occupied, the server reports the conflict and retries.

Before native RSD or app-inventory requests, Luna performs SideInstaller's active route check: it binds a temporary TCP listener, dials `10.7.0.1` on that port, and requires the reflected connection to return from the device address. A VPN interface alone is not treated as proof that Loopback works.

The settings screen can export the profile for import into the official WireGuard app. The responder runs while Luna is foregrounded or a native sideloading operation is active, pauses when Luna enters the background, and resumes when Luna returns. This deliberately releases UDP port `51820` while Luna is backgrounded. Luna also detects the LocalDevVPN interface address `10.7.1.1`; when that interface is present, it skips starting its own WireGuard server and uses the same device route `10.7.0.1`.

This is still not a completed sideloading engine. The Loopback/profile, pairing, RSD and inventory paths have not yet been validated against a physical iPhone, and Luna does not yet perform signing, provisioning, installation or refresh operations. The BoringTun dependency is BSD-3-Clause and the MIT idevice dependency is GPL-compatible; neither SideInstaller's custom source nor its static WireGuard keys are copied.

## Pairing and Loopback

- Native Luna pairing needs Wi-Fi and Luna's Local Network permission.
- Enable Developer Mode in Settings → Privacy & Security.
- iOS 27+: Luna can generate its own RemotePairing file without a computer. For native device services, export Luna-Loopback.conf, import and enable it in WireGuard, then return to Luna; the responder resumes automatically. Alternatively use an already-active LocalDevVPN route. Luna authenticates the RemotePairing identity, performs the RSD handshake with a stable host UUID, and can query a read-only user-app inventory through the RemoteXPC-aware installation_proxy connector.
- iOS 17–26: import a classic pairing file made on a computer. Luna can authenticate its Lockdown TLS session and query a read-only user-app inventory through installation_proxy over Loopback. This is not computer-free pairing.
- Apple sign-in, signing/provisioning, installation and in-app self-update are implemented in code (see above) but still need physical-device validation; fully automatic background refresh is not implemented.

## Native Luna implementation roadmap

### 1. Authenticated device transport (host and RSD probe added)
- Physically validate the RemotePairing/TLS-PSK/CDTunnel/RSD probe and handle iOS 27.2+ host UUID requirements.
- Run the Loopback self-check on a physical iPhone over both WireGuard and LocalDevVPN; verify inactive or proxy-only routes fail clearly.
- Connect to the discovered installation, misagent and CoreDevice services using the authenticated RSD session.
- Implement the iOS 17–26 Lockdown/CoreDevice transport for supported imported pairing records.
- Discover the actual device UDID from the authenticated session where possible. A manually pasted UDID (validated 8-16 hex or legacy 40-hex, Keychain-stored) may be used for Apple device registration/signing-profile creation when pairing has not provided one; it is never proof of identity and cannot by itself install — on-device install/update still requires the paired RSD/Lockdown transport.
- Reconnect safely after iOS suspends the app and revalidate the session before device operations.

### 2. Apple authentication and developer portal
- Implement Apple sign-in with anisette, two-factor verification and team selection.
- Keep session tokens and private keys in Keychain; never store raw passwords.
- Implement device registration, App ID creation, development certificates and provisioning-profile lifecycle.
- Redact all credentials, tokens and verification codes from logs.

### 3. Signing and installation
- Parse IPA archives safely and preserve required bundle structure and entitlements.
- Sign the main app and all embedded extensions with the selected team and profile.
- Install/update through the authenticated device installation service.
- Verify installed bundle identity and signing state after installation.

### 4. App inventory and refresh
- Enumerate sideloaded apps and profile expiry.
- Add Refresh All and per-app refresh.
- Use profile-only replacement only when bundle identity, entitlements, certificate and team constraints are verified; otherwise full re-sign/install.
- Preserve app data and verify the resulting profile after refresh.

### 5. Luna Loopback (profile and responder foundation added)
- Validate the BoringTun responder and exported profile with the official WireGuard app on a physical iPhone.
- Verify LocalDevVPN route detection and recover cleanly from tunnel/server restarts.
- Integrate Loopback automatically with the authenticated RSD connection lifecycle.

## Current native-engine limitation

Luna now has a native iOS 27 RemotePairing host, a WireGuard/LocalDevVPN Loopback foundation and a Rust RSD probe that attempts pair verification, establishes TLS-PSK/CDTunnel and enumerates RSD services. These additions still need a successful iOS CI build and physical-device validation. Apple sign-in, signing/provisioning, installation and in-app self-update are implemented in code (see above) but still need physical-device validation; fully automatic background refresh is not implemented. The pre-signed IPA install operation now exists over both RSD and classic Lockdown, pending CI and physical-device validation. A read-only installation_proxy inventory attempt is present but unvalidated.
