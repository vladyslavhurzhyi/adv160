# Volume reliability fix — 2026-12-03

## Report
Volume worked for a few handlebar presses, then stopped. Music track controls work.
No device log was supplied; the exact on-device failure is not established.

## Source changes
- Explicit VolumeUp/VolumeDown functions now reach the media handler on the Volume page.
- Volume keys (including mapped Up/Down) use a fixed 450 ms rate limit. Suppressed
  notifications no longer renew the volume suppression window indefinitely.
  Track and menu holds retain their original quiet-gap suppression behavior.
- The visible MPVolumeView is attached outside the NavigationStack, not inside the
  scrolling HomeView. Its reference is refreshed and cleared on dismantling.
- Programmatic requests are serialized and derive their next target from observed
  system outputVolume, not the slider value just written by this app.
- Queue limited to four requests; queued presses older than one second or with a
  changed control/app-state/route are discarded, not replayed after resuming.
- Result checks read system outputVolume (up to 400 ms); unavailable/unconfirmed
  requests are distinguished from confirmed requests. No automatic retry.
- Raw button, routing and repeat-suppression diagnostics identify where commands stop.

## Verification performed in this workspace
- Inspected dispatch, repeat suppression, volume view lifecycle and request queue.
- git diff --check: passed.
- bash -n App/run-tests.sh App/build-ipa.sh: passed.
- Added Swift regressions for direct/mapped routing, limits, invalid values,
  unconfirmed output, stale presses and sustained volume/track/menu button bursts.
- App/run-tests.sh attempted but could not run: this host is Linux and has no
  macOS/Xcode/Apple SDKs. Swift tests are NOT reported as passed.
- No iOS compilation, physical-device, Bluetooth, audio-route or lock-screen test
  was possible here. Archive is source code, not an IPA or a verified device fix.

## Build and device acceptance
Build using BUILD-START-HERE.md and run bash App/run-tests.sh on macOS first.
Apple frameworks and the pinned Google Navigation dependency require the relevant
Xcode/SDK. Do not remove pairing or erase the scooter key for this test.

On a stopped scooter, play audio at a moderate level:
1. Confirm the visible system slider changes audible volume.
2. In Volume, alternate up/down at least 20 times, first slowly, then in bursts.
   A sustained same-direction burst should keep responding at the bounded rate,
   rather than stop until a long quiet gap. Do not confuse reaching 0/100% with failure.
3. Visit Diagnostics and Maps, return, and repeat. Keep the system slider visible.
4. Test switching audio output, then lock/unlock and return to the app. No old
   volume press should be replayed later. Background success is not assumed.
5. Confirm Music holds do not skip multiple tracks and menu navigation is unchanged.
6. If it stops, export Diagnostics → Log → Share log immediately. Note whether
   the app was open/locked and which audio output was in use; avoid resetting pairing.

## Platform constraint
MPVolumeView is Apple's user-operated system volume UI. Sending UISlider actions
programmatically remains best-effort, not a supported system-volume setter.
No private volume API, silent background audio or forced audio-session activation
was added. A physical iPhone is required: the Simulator cannot change volume
through MPVolumeView.

References:
- https://developer.apple.com/documentation/mediaplayer/mpvolumeview
- https://developer.apple.com/documentation/avfoundation/avplayer/volume
