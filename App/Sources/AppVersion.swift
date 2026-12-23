import Foundation

/// Installed IPA metadata, not a hardcoded label that can misidentify old builds.
enum AppVersion {
    static var label: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "ADV160 Link \(version) (build \(build))"
    }
}
