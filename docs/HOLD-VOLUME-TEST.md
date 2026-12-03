# Experimental hold-to-volume

Source changes only; not compiled or verified on iPhone/ADV160.

Existing protocol functions: Previous=1, Next=2, Back=3, Select=4,
VolumeUp=5, VolumeDown=6. Function names do not identify physical directions.
The user's up/down buttons currently produce track actions; confirm which
direction emits Next before describing the mapping as up/down.

New behavior:
- Track repeats spaced less than 0.5 seconds apart form one gesture.
- A gesture lasting at least 0.6 seconds requests one 5% volume step.
- Next hold increases; Previous hold decreases. No track action for a hold.
- A short gesture dispatches its track action after 0.5 seconds of silence.
- Disconnect, Bluetooth loss, connection change and other button events cancel
  deferred gestures. Separate fast taps may be mistaken for a hold because
  the protocol supplies no release event.
- VolumeUp/VolumeDown events also request volume changes.
- MPVolumeView is visible on the home screen. Programmatic slider interaction
  is experimental, not a supported system-volume setter. Log text reports a
  request, not confirmed success. No new audio session or background-audio mode.

Required acceptance on Mac/device:
1. Build with App/build-ipa.sh on a Mac with Xcode and XcodeGen.
2. In foreground, play audio at low volume. Confirm the visible slider works.
3. Tap Next and Previous individually: exactly one track action each, no volume.
4. Hold each for 1–2 seconds: one volume step in the expected direction, no track.
5. Release and hold again: another step. Check 0%/100% limits.
6. Disconnect or switch dashboard mode during the quiet interval: no late track.
7. Try quick double taps and direction changes; note the repeat/hold ambiguity.
8. Test screen lock/background separately; do not claim support until verified.

Local verification: git diff --check. No Swift compiler or Xcode available.
Apple API reference: https://developer.apple.com/documentation/mediaplayer/mpvolumeview
