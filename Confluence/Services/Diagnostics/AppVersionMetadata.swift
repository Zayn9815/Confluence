import Foundation

/// Single source of truth for Confluence app version, build number, and bundle identifier metadata.
/// Reads live values from `Bundle.main.infoDictionary` at runtime and falls back to the current
/// `project.yml` release metadata when running in unit-test or unbundled contexts.
public enum AppVersionMetadata {
    public static let fallbackShortVersion = "2.2.0"
    public static let fallbackBuildNumber = "8"
    public static let bundleIdentifier = "com.bilal.confluence"

    public static var currentShortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? fallbackShortVersion
    }

    public static var currentBuildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? fallbackBuildNumber
    }
}
