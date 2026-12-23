# Music/menu and embedded Google navigation — implementation status

## Implemented in source, not device-verified

- Display transmission is ON by default (`Features.drawOnDash`, `SABClient.displayEnabled`).
- Send only to a ready connection in phone-screen mode with advertised MYSTERY_BOX capability.
- Existing RoadSync palette 0–18 only. No custom palette or arbitrary bitmap upload.
- Back or Menu opens a two-item menu. Previous/Next selects Music/Navigation; Select enters.
- In either content section: short Previous/Next changes track; hold retains the existing one-step
  volume heuristic. Select toggles music. Menu selection does not change track or volume.
- Music: iOS-reported volume %, built-in music icon 111, play/pause and next action icons.
  Previous track works and has textual feedback (`|<<`). A dedicated *native previous-action*
  icon ID has not been established; do not claim that all four icons are verified on the bike.
- Volume changes temporarily add a percentage to the navigation header without hiding the arrow, distance or road name.
- Phone has previous, play/pause and next system-symbol buttons, section selection and display toggle.
- The Google model is owned by the App; leaving its view or selecting Music retains the route.
- Select destination by long press on the embedded Google map or tap a POI. Start/Stop buttons.
  Address autocomplete is not included in this version. Uses driving mode (not guaranteed motorcycle routing).
- Native maneuver icon, turn distance and road name are projected. Unknown maneuvers use a neutral
  navigation icon, not a guessed direction. Roundabout exit is included when supplied by Google.
- Calculating/rerouting/stopped/error/arrival states clear old directions. Guidance older than
  20 seconds is replaced on the next display refresh (Bluetooth heartbeat or other event).
- ASCII display path transliterates non-Latin names and caps at 30 bytes.
- A rejected screen command disables display transmission; re-enable with the phone toggle to retry.

## Google setup

1. Use macOS with Xcode 26+ and XcodeGen. SDK is pinned to GoogleNavigation 11.4.0, iOS 17+.
2. In an authorized Google Cloud project enable Navigation SDK and Maps SDK for iOS.
   Google requires billing configuration. No billing or account changes were performed here.
3. Copy `App/Config/GoogleMaps.example.xcconfig` to `GoogleMaps.xcconfig` and set the API key.
   The latter file is git-ignored. Restrict the key to the app bundle ID and required APIs.
   The key is embedded in the signed client app, as required by the SDK; it is not a server secret.
4. `bash App/run-tests.sh`, then `bash App/build-ipa.sh`.
5. Open Google Maps navigation inside ScooterLink, accept Google's terms and location permissions.
   Choose a destination on the map; tap Start route. Missing key does not prevent music controls.
6. Background location capability and authorization request are included. Locked-screen Bluetooth
   updates and volume adjustment are NOT proved; test on the actual iPhone.

This is embedded Google Navigation, not a reader of routes/Live Activities from the separate Google Maps app.

## Acceptance on a stationary scooter / simulator

- Connect: verify Music text, music glyph, play/pause and next glyphs on the **actual dash**.
- Change volume and compare reported percentage with iPhone. A command request is not proof of success.
- Previous/Next short presses change one track; hold changes one volume step, no track skip.
- Back → Menu → Previous/Next → Select switches pages without triggering media actions.
- Start a route; compare left/right, U-turn, roundabout number and distances with the SDK map.
- Switch Music/Navigation while route updates continue. Stop must remove old directions.
- Test failed route, denied location, lost location, rerouting, arrival, reconnect and phone lock.
- If dash reports a rejected frame, inspect status/error offset; do not repeatedly auto-send rejected frames.

## Evidence and verification limits

- Local `docs/PROTOCOL.md` and upstream reverse-engineered RoadSync 23.10.20 notes:
  https://github.com/Massacre80/handlebar-link/blob/main/docs/protocol/SAB_PROTOCOL.md
  (§6.4–6.6; icon IDs and optional tint-byte encoding). These are not ADV160 acceptance results.
- Google 11.4.0 binary headers were inspected locally to verify maneuver raw values and event signatures.
- https://developers.google.com/maps/documentation/navigation/ios-sdk/nav-only-feed
- https://developers.google.com/maps/documentation/navigation/ios-sdk/route
- https://developers.google.com/maps/documentation/navigation/ios-sdk/xcode-setup
- Linux checks: Swift tree-sitter syntax parse, YAML structure, shell syntax, git diff whitespace.
  These do not type-check Swift or replace an Xcode build. Native protocol/state tests were added,
  but cannot run here without Apple frameworks. No API key was supplied and no live route was tested.

## Ignition-cycle reconnect correction

The screenshot showed service discovery timing out and retry being stopped because
`reachedReady` was reset at the start of each connection attempt. The correction uses the
saved target ID (written only after successful setup), not that per-attempt flag.

- Failed setup explicitly cancels the unusable connection before retrying.
- Known targets retry with bounded backoff (at most six retries; tap Reconnect to restart).
- A normal ignition-off disconnect immediately queues a pending CoreBluetooth connection;
  automatic pending connects no longer expire after 25 seconds with ignition off.
- Manual Disconnect and Scan cancel scheduled retries. New devices still require selection.
- Code 14 (peer removed pairing information) pauses retries and shows pairing-repair guidance.
- Service invalidation triggers fresh discovery via reconnect. Stale target callbacks are ignored.
- No Bluetooth bond or Keychain key is automatically deleted.

This addresses confirmed retry-control defects, not a proved root cause of the scooter's
service-discovery timeout. On-device ignition-cycle and locked-screen tests remain required.
