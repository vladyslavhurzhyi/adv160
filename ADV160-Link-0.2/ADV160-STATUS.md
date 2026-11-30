# ADV160 Link 0.2 — experimental ScooterLink fork

Not compiled or verified on an ADV160. The RoadSync protocol is inherited, not established as compatible.

Separate application identity: com.vldlla.adv160link. Separate iOS preferences and Keychain namespace. Display name ADV160 Link. First-time connection requires explicit device selection; only a device that reached Ready is remembered for reconnect. Visible Find my ADV160 action and immediate log on connection. Connection deadline 25 seconds, service discovery deadline 20 seconds, stop repeated retries before Ready. Reset scan preserves keys. Error domain/code recorded.

## Build
On a Mac with full Xcode and XcodeGen: `bash App/build-ipa.sh`.
Output: App/build/ADV160-Link-0.2-unsigned.ipa. Sign/install with Sideloadly. Unsigned IPA cannot be installed directly. Alternatively use App/install-device.sh with your signing configuration and paired iPhone.

## Hardware verification still required
Confirm app installed alongside ScooterLink, fresh device list, timeout if absent, selection of actual Honda, Connected, services, security validation, Ready, real handlebar events. Verify manual scan cancels pending connection, no retry loop before Ready, reconnect after ignition cycle following successful setup. Never treat display name or Connecting as successful connection.

Linux checks: git diff --check and bash -n only; no Swift compiler/Xcode or connected Mac available. Original upstream LICENSE retained.

## 0.2 implementation — 2026-11-30
- Discovery restricted to RoadSync, device information and battery services. No HID/DFU discovery or subscriptions.
- Required button and receipt subscriptions must actually activate before Ready.
- Vehicle capabilities are displayed; colours registered only if advertised display capability bit 2 is present. No fabricated ADV model ID.
- Device model and firmware read from standard Device Information, not DFU.
- Bluetooth names trimmed at control characters; explicitly nonconnectable advertisements excluded.
- Unsupported writes fail explicitly; both write types respect negotiated lengths; no-response writes wait for backpressure readiness.
- Unknown Security.Status stops rather than assuming an unpaired vehicle. Authentication remains mandatory.
- Optional setup-before-authentication order in Devices, off by default and sampled per connection. Button events during setup cannot trigger media actions.
- Rejected assignments prevent Ready instead of silently presenting success.

Evidence: https://github.com/Massacre80/handlebar-link/blob/main/docs/protocol/SAB_PROTOCOL.md (RoadSync 23.10.20 / CB350; NOT ADV160 verification).
Upstream: https://github.com/gdorgian/ScooterLink/blob/main/docs/PROTOCOL.md (PCX2025).
The alternative order is an experiment, not an exact reimplementation of Android's separate GATT clients or optional security behavior. No manual Android createBond equivalent added to iOS. These changes do not establish the cause of a pre-didConnect failure.

Acceptance on Mac/hardware: build with Xcode; connect to a fresh advertised target; verify device profile; force missing required subscription and rejected assignment and ensure no Ready; check default authentication-first and optional setup-first on separate connections; check key validation remains required in both; receive actual button events; ignition reconnect. Verify backpressure resumes and disconnect releases its waiter. No hardware cases executed here.
