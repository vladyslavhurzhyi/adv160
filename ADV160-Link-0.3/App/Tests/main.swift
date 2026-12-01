import Foundation
import Security

var failures = 0
func check(_ ok: Bool, _ name: String) { print(ok ? "PASS" : "FAIL", name); if !ok { failures += 1 } }

// CRC: CRC-16/ARC check value, and the first entries of RoadSync's table (Checksum.java).
check(SABCrypto.crc16(Array("123456789".utf8)) == 0xBB3D, "crc16 ARC check value 0xBB3D")
check(SABCrypto.crc16([1]) == 49345, "crc16 table[1] = 49345 like RoadSync")
check(SABCrypto.crc16LE([3]) == [UInt8(SABCrypto.crc16([3]) & 0xFF), UInt8(SABCrypto.crc16([3]) >> 8)], "crc LE order")

// RSA exchange round trip: simulate the scooter encrypting [pad|key|crc] to our modulus.
let priv = try SABCrypto.makeRSAKey()
let cmd = try SABCrypto.secureExchangeCommand(privateKey: priv)
check(cmd.count == 129 && cmd.first == 0x02, "exchange command = 0x02 + 128-byte modulus (\(cmd.count))")
let aesKey = (0..<16).map { _ in UInt8.random(in: 0...255) }
var block = [UInt8](repeating: 0, count: 110) + aesKey + SABCrypto.crc16LE(aesKey)
block[0] = 0; block[1] = 0x42
let cipher = SecKeyCreateEncryptedData(SecKeyCopyPublicKey(priv)!, .rsaEncryptionRaw, Data(block) as CFData, nil)! as Data
let recovered = try SABCrypto.aesKey(fromExchangeResponse: cipher, privateKey: priv)
check(recovered == Data(aesKey), "AES key recovered from RSA block")

// AES-ECB/PKCS7 against openssl, and a simulated validation answer.
let key = Data((0..<16).map { UInt8($0) })
let enc = try SABCrypto.aes(encrypt: true, key: key, data: Data([3, 1, 2]), padding: true)
print("AESHEX", enc.map { String(format: "%02x", $0) }.joined())
let vcmd = try SABCrypto.validationCommand(key: key)
check(vcmd.count == 18 && vcmd.prefix(2) == Data([1, 0]), "validation command = 01 00 + 16 bytes")
let answer = Data([0x01, 0x00]) + (try SABCrypto.aes(encrypt: true, key: key, data: Data([1, 0x2A, 0, 0, 0]), padding: true))
check(try SABCrypto.checkValidationResponse(answer, key: key) == 42, "validation answer parsed, increment 42")

// Assignments match AssignmentBuilder byte layout.
let a = Assignments.all(includeColors: true)
check(a.count == 27, "27 assignments (10 functions + 17 colours)")
check(a[0] == [1, 1, 0, 5, 1, 7, 0x80, 0], "volume-up assignment bytes")
check(a[2] == [1, 3, 0, 1, 2], "previous assignment bytes")
check(a[10] == [2, 11, 0, 2, 0xD6, 0x47, 0x47], "first colour (negative) bytes")
// Live screen layout (CommandBuilder.f): header + 4 fixed + left + right + content icon + lines.
let screen = LiveScreen(header: "14:32", line1: "47 km/h", line2: "Playing", leftAction: DashIcon.pause, rightAction: DashIcon.next, colors: .theme)
let enc2 = [UInt8](screen.encode(requestId: 7))
var expected: [UInt8] = [1, 7, 14, 5]
expected.append(contentsOf: "14:32".utf8)
expected.append(contentsOf: [0, 2, 14, 1, 1, 4, 0, 13, 2, 1, 5, 0, 13, 15, 0, 7])
expected.append(contentsOf: "47 km/h".utf8)
expected.append(contentsOf: [0, 7])
expected.append(contentsOf: "Playing".utf8)
expected.append(0)
check(enc2 == expected, "live screen bytes")
let bare = [UInt8](LiveScreen(header: "Hi", line1: nil, line2: nil, leftAction: nil, rightAction: nil, colors: .theme).encode(requestId: 1))
check(bare == [1, 1, 14, 2, 72, 105, 0, 2, 14, 0, 0, 15, 0, 0, 0], "live screen without actions/lines")
check(LiveScreen.clean("Ελλάδα café 🚀 " + String(repeating: "x", count: 40)).count == 30, "text cleaned and capped at 30")
let themed = Assignments.all(includeColors: true, theme: Theme(red: 1, green: 0, blue: 0).palette)
check(themed.count == 27 && themed[22] == [2, 23, 0, 14, 255, 0, 0] && themed[21] == [2, 22, 0, 13, 255, 89, 89], "theme replaces orange slots")
// Content icon carries exactly one tint byte; absent icon must not carry a tint.
let nav = LiveScreen(header: "Nav", line1: "RIGHT 250 m", line2: "Main Road",
                     leftAction: nil, rightAction: nil, colors: .theme, contentIcon: 44)
let navBytes = [UInt8](nav.encode(requestId: 8))
check(Array(navBytes[12...14]) == [15, 44, 0], "navigation content background/icon/tint")
check(String(bytes: LiveScreen.clean("Москва"), encoding: .utf8) == "Moskva", "Cyrillic road name transliterated")
check(DashManeuver.fromGoogle(rawValue: 6).icon == 53, "left does not become right")
check(DashManeuver.fromGoogle(rawValue: 7).icon == 44, "right icon")
check(DashManeuver.fromGoogle(rawValue: 999).icon == 92, "unknown maneuver never invents a turn")
check(DashManeuver.fromGoogle(rawValue: 43, exit: 8).icon == 69, "clockwise eighth exit")
check(DashManeuver.fromGoogle(rawValue: 44, exit: 8).icon == 77, "counterclockwise eighth exit")
check(DashManeuver.fromGoogle(rawValue: 43, exit: 9).icon == 49, "unsupported exit uses generic roundabout")
check(DashManeuver.distance(.nan) == "--", "invalid distance hidden")
check(DashManeuver.distance(-1) == "--", "negative distance hidden")
check(DashManeuver.distance(250) == "250 m", "meter distance")
check(DashManeuver.distance(1200) == "1.2 km", "kilometer distance")
let ride = RideState()
ride.navigationScreen = nav
ride.navigationUpdatedAt = Date()
check(ride.rideScreen(colors: .theme, page: .navigation) == nav, "navigation page shows active route")
check(ride.rideScreen(colors: .theme, page: .music).header == "Music", "music page does not get replaced by route updates")
check(ride.rideScreen(colors: .theme, page: .music).line1 == "Track title unavailable", "missing metadata has explicit fallback")
ride.trackTitle = "My track"
let musicScreen = ride.rideScreen(colors: .theme, page: .music)
check(musicScreen.line1 == "My track", "music screen shows the track title")
check(musicScreen.contentIcon == 0 && musicScreen.leftAction == nil && musicScreen.rightAction == nil, "music compatibility screen has no icons")
check(ride.rideScreen(colors: .theme, page: .volume).line1 == "Volume 0%", "volume page remains separate from track title")
check(DashPage.allCases == [.music, .volume, .navigation], "menu offers both music and volume")
ride.trackTitle = nil
ride.showFeedback("Volume change requested")
check(ride.rideScreen(colors: .theme, page: .navigation).header.contains("Vol"), "temporary volume in navigation header")
check(ride.rideScreen(colors: .theme, page: .navigation).contentIcon == 44, "volume never hides turn arrow")
check(ride.rideScreen(colors: .theme, page: .navigation).line1 == "RIGHT 250 m", "volume never hides turn distance")
ride.feedbackUntil = .distantPast
check(ride.rideScreen(colors: .theme, page: .navigation) == nav, "overlay expiry restores navigation")
ride.navigationUpdatedAt = Date().addingTimeInterval(-21)
check(ride.rideScreen(colors: .theme, page: .navigation).contentIcon == 0, "stale guidance clears directional icon")
ride.navigationScreen = nil
check(ride.rideScreen(colors: .theme, page: .navigation).line1 == "No active route", "stopped route has no stale arrow")
check(ReconnectPolicy.delay(verified: true, userStopped: false, pairingLost: false, attempts: 0, wasReady: true) == 0, "ignition loss reconnects known scooter immediately")
check(ReconnectPolicy.delay(verified: true, userStopped: false, pairingLost: false, attempts: 0, wasReady: false) == 2, "known scooter retries failed setup without reaching Ready this time")
check(ReconnectPolicy.delay(verified: false, userStopped: false, pairingLost: false, attempts: 0, wasReady: false) == nil, "unknown device never auto-retried")
check(ReconnectPolicy.delay(verified: true, userStopped: true, pairingLost: false, attempts: 0, wasReady: true) == nil, "manual Disconnect is respected")
check(ReconnectPolicy.delay(verified: true, userStopped: false, pairingLost: true, attempts: 0, wasReady: true) == nil, "pairing lost requires repair, not reconnect loop")
check(ReconnectPolicy.delay(verified: true, userStopped: false, pairingLost: false, attempts: 5, wasReady: false) == 30, "retry delay capped")
check(ReconnectPolicy.delay(verified: true, userStopped: false, pairingLost: false, attempts: 6, wasReady: false) == nil, "repeated setup failures are bounded")
exit(failures == 0 ? 0 : 1)
