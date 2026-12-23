import Foundation
#if os(iOS)
import MediaPlayer
#endif

/// Song shown on the dash. Either field may be missing.
struct TrackInfo: Equatable {
    var title: String?
    var artist: String?
    var isEmpty: Bool {
        (title ?? "").trimmingCharacters(in: .whitespaces).isEmpty
            && (artist ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// System-wide media control through the private MediaRemote framework (what Control
/// Center uses). Works on whatever app is playing, if iOS lets a sideloaded app call it.
enum MediaControl {
    enum Command: UInt32 {
        case play = 0, pause = 1, togglePlayPause = 2, next = 4, previous = 5
    }

    private typealias SendCommand = @convention(c) (UInt32, CFDictionary?) -> Bool

    private static let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW)

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }

    private static let sendCommand = symbol("MRMediaRemoteSendCommand", as: SendCommand.self)

    // MARK: Now playing (song + artist)

    /// Rider switch, off by default. Earlier builds crashed near connection while this private
    /// call was enabled, so it is opt-in and guarded: a crash during the call turns it off.
    static let trackInfoKey = "showTrackInfo"
    private static let inFlightKey = "nowPlayingCallInFlight"
    static var trackInfoEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: trackInfoKey) }
        set { UserDefaults.standard.set(newValue, forKey: trackInfoKey) }
    }

    /// Call once at launch. True when the previous run died inside the private call:
    /// the feature is then switched off instead of crashing on every connection.
    static func recoverFromCrashedLookup() -> Bool {
        guard UserDefaults.standard.bool(forKey: inFlightKey) else { return false }
        UserDefaults.standard.set(false, forKey: inFlightKey)
        trackInfoEnabled = false
        return true
    }

    // void MRMediaRemoteGetNowPlayingInfo(dispatch_queue_t, void (^)(CFDictionaryRef))
    private typealias GetNowPlaying = @convention(c) (DispatchQueue, @escaping ([String: Any]) -> Void) -> Void
    private static let getNowPlaying = symbol("MRMediaRemoteGetNowPlayingInfo", as: GetNowPlaying.self)

    /// Song and artist of whatever app is playing (Spotify, YouTube Music, Apple Music…),
    /// if iOS answers a sideloaded app. Falls back to Apple Music's public player.
    static func fetchTrack(_ completion: @escaping (TrackInfo?) -> Void) {
        guard trackInfoEnabled else { completion(nil); return }
        guard let getNowPlaying else { completion(appleMusicTrack()); return }
        UserDefaults.standard.set(true, forKey: inFlightKey)
        getNowPlaying(DispatchQueue.main) { info in
            UserDefaults.standard.set(false, forKey: inFlightKey)
            let track = TrackInfo(title: info["kMRMediaRemoteNowPlayingInfoTitle"] as? String,
                                  artist: info["kMRMediaRemoteNowPlayingInfoArtist"] as? String)
            completion(track.isEmpty ? appleMusicTrack() : track)
        }
    }

    private static func appleMusicTrack() -> TrackInfo? {
        #if os(iOS)
        // Public API, Apple Music only, needs the media library permission.
        guard MPMediaLibrary.authorizationStatus() == .authorized,
              let item = MPMusicPlayerController.systemMusicPlayer.nowPlayingItem else { return nil }
        let track = TrackInfo(title: item.title, artist: item.artist)
        return track.isEmpty ? nil : track
        #else
        return nil
        #endif
    }

    @discardableResult
    static func send(_ command: Command) -> String {
        guard let sendCommand else { return "MediaRemote not available" }
        return sendCommand(command.rawValue, nil) ? "\(command) sent" : "\(command) REFUSED by iOS"
    }
}

