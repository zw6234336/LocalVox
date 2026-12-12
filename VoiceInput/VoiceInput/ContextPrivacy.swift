import Foundation

struct ContextApplication: Equatable {
    let bundleIdentifier: String?
    let localizedName: String?
}

/// Local policy for optional contextual signals (recent same-app utterances, window/cursor
/// context, or clipboard text) passed to a user-configured LLM.
/// The policy intentionally knows nothing about transcript content; it only decides
/// whether reading context is permitted for the current application.
final class ContextPrivacyStore {
    static let shared = ContextPrivacyStore()

    private static let blockedApplicationsKey = "contextBlockedApplications"
    private static let sensitiveBundlePrefixes = [
        "com.agilebits.",
        "com.apple.keychainaccess",
        "com.bitwarden.",
        "com.lastpass.",
        "com.dashlane.",
        "com.keepersecurity.",
        "com.strongbox."
    ]
    private static let sensitiveNameTokens = ["密码", "钥匙串", "password", "keychain"]

    private let defaults: UserDefaults
    private var cachedBlockedBundleIdentifiers: Set<String>

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.cachedBlockedBundleIdentifiers = Set(
            defaults.stringArray(forKey: Self.blockedApplicationsKey)?.map { $0.lowercased() } ?? []
        )
    }

    func allowsContext(for application: ContextApplication?) -> Bool {
        guard let application else { return false }
        if isPermanentlyProtected(application) { return false }
        guard let bundleIdentifier = application.bundleIdentifier?.lowercased(), !bundleIdentifier.isEmpty else {
            return false
        }
        return !cachedBlockedBundleIdentifiers.contains(bundleIdentifier)
    }

    func allowsClipboardContext(for application: ContextApplication?) -> Bool {
        allowsContext(for: application)
    }

    func isPermanentlyProtected(_ application: ContextApplication?) -> Bool {
        guard let application else { return true }
        return isBuiltInSensitiveApplication(application)
    }

    func isBlocked(_ application: ContextApplication?) -> Bool {
        guard let application else { return true }
        if isPermanentlyProtected(application) { return true }
        guard let bundleIdentifier = application.bundleIdentifier?.lowercased() else { return true }
        return cachedBlockedBundleIdentifiers.contains(bundleIdentifier)
    }

    func setBlocked(_ blocked: Bool, for application: ContextApplication) {
        guard let bundleIdentifier = application.bundleIdentifier?.lowercased(), !bundleIdentifier.isEmpty else { return }
        if blocked {
            cachedBlockedBundleIdentifiers.insert(bundleIdentifier)
        } else {
            cachedBlockedBundleIdentifiers.remove(bundleIdentifier)
        }
        defaults.set(Array(cachedBlockedBundleIdentifiers).sorted(), forKey: Self.blockedApplicationsKey)
    }

    func removeAllUserBlocks() {
        cachedBlockedBundleIdentifiers.removeAll()
        defaults.removeObject(forKey: Self.blockedApplicationsKey)
    }

    private func isBuiltInSensitiveApplication(_ application: ContextApplication) -> Bool {
        let bundleIdentifier = application.bundleIdentifier?.lowercased() ?? ""
        if Self.sensitiveBundlePrefixes.contains(where: { bundleIdentifier.hasPrefix($0) }) {
            return true
        }
        let name = application.localizedName?.lowercased() ?? ""
        return Self.sensitiveNameTokens.contains(where: { name.contains($0) })
    }
}
