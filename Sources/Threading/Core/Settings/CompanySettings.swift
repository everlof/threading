import Foundation

// MARK: - Company Settings

/// The switch for companies: Settings ▸ Companies ▸ *Group accounts by company*.
///
/// **Off by default, and off means as before.** While it is off no account list groups, no
/// project resolves a company, `AgentAccount.companyID` is nil on every login and nothing reads
/// `CompanyStore` at all, though every company stays stored for the day it is switched back on.
/// Each consumer asks this switch before the store, so an off switch costs one defaults read.
///
/// Through `PreferenceStore` for the reason `LimitRecoverySettings` is: it is the user's choice,
/// and the test bundle is hosted in the app, so `.standard` here would be the developer's own
/// copy of Threading grouping or not grouping because a suite said so.
@MainActor
enum CompanySettings {

    /// Not private, so a test can name the key it seeds in its own suite.
    static let storageKey = "companiesEnabled"

    /// Whether companies are on, in the user's preferences.
    static var isEnabled: Bool {
        get { isEnabled(in: PreferenceStore.shared) }
        set { setEnabled(newValue, in: PreferenceStore.shared) }
    }

    /// The same switch in a given domain, for a test over a suite of its own.
    static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: storageKey)
    }

    /// Switches companies on or off. Off removes the key rather than storing `false`, so a
    /// switch turned back off and one never touched are the same stored answer.
    ///
    /// Posts `AccountPreferencesDidChange` as well as `CompaniesDidChange`: every account list
    /// groups or stops grouping with this switch, and those lists already rebuild on the first.
    static func setEnabled(
        _ isEnabled: Bool,
        in defaults: UserDefaults,
        notificationCenter: NotificationCenter = .default
    ) {
        guard isEnabled != self.isEnabled(in: defaults) else { return }
        if isEnabled {
            defaults.set(true, forKey: storageKey)
        } else {
            defaults.removeObject(forKey: storageKey)
        }
        notificationCenter.post(CompaniesDidChange())
        notificationCenter.post(AccountPreferencesDidChange())
    }
}
