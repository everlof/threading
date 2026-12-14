import Foundation
import ThreadingRemoteKit

/// Closed source identities for persisted app settings.
///
/// Persistence keys remain strings because they are a compatibility contract on disk. Production
/// code never names an identity with a string, though: it receives an `AppSettingDescriptor<T>`
/// from `AppSettingDefinitions`, so misspelling `githubAppClientID` is a compiler error.
enum AppSettingIdentity: String, CaseIterable, Sendable {
    case defaultAgentKind
    case githubAppClientID
    case restoresLastSession
    case restoresRunningSessions
    case sessionRestorePolicy
    case sessionRestoreWindowDays
    case sessionRestoreLimit
    case keepsPinnedSessionsAwake
    case newChatOpeningPrefix
    case newChatOpeningSuffix
    case legacyClosingConfirmation
    case suppressedConfirmations
    case hiddenNotices
    case closingConfirmationMigration
    case usesAgentTitleInSidebar
    case groupsSessionsByBranch
    case groupsLoneBranches
    case compactsSidebarTree
    case followsCheckoutBranch
    case sidebarSessionOrder
    case sidebarSessionOrderIsReversed
    case previewsSidebarChats
    case nativeSidebarGroupByFact
    case nativeSidebarSortByFact
    case promptReturnKey
    case discoversProjectIcons
    case discoversAccountAvatars
    case harmonizesTerminalBackgrounds
    case agentsUseTerminalPalette
    case playsThemeMotion
    case playsThemeSounds
    case sharesThemeAudio
    case themeAudioSource
    case themeReactsToActivity
    case themeReactionStrength
    case convertsDroppedImages
    case copiesTerminalSelection
    case notifiesOnAttention
    case notifiesOnBankedReset
    case notifiesOnUsageWindowReset
    case usageResetNotificationMinimumPercent
    case disabledAttentionAlerts
    case legacyPlaysAttentionAlertSound
    case attentionAlertSound
    case terminalBellSound
    case soundEventChoices
    case showsHiddenProjects
    case unhidesProjectsOnWriting
    case autoHidesInactiveProjects
    case projectAutoHideDays
    case silencesAllSounds
    case disabledAttachmentDetectionAgentKinds
    case includesAttachmentsOutsideProject
    case capturesPageBeforeAgentActions
    case managedWorkspaceLocation
    case sessionCheckoutAuthorityPolicy
    case checkoutNoticesMuted
    case disabledToolGroupIDs
    case usesContainedExtensionLauncher
    case usesMCPStdioBridge
    case showsMainThreadStallHUD
    case ptyHostEnabled
    case developerRemoteHostBinaryDirectory
    case prependsCommandLineToolsToPATH
    case workspaceNavigatorSelection
    case sourceControlProviderConnections
    case reportsClaudeLifecycleEvents
    case installsCodexHooks
    case readsClaudeLoginFromKeychain
    case suppressesClaudeStatusLine
    case bypassesCodexHookTrust
    case claudeRemoteControl
    case claudeTerminalRenderer
    case claudeStartupSpeed
    case codexStartupSpeed
    case defaultPermissionMode
    case localDiagnosticsEnabled
    case sentryDiagnosticsEnabled
    case workroomsEnabled
    case workroomTunnelProvider
    case workroomNgrokDomain
    case workroomOwnerHandle
    case workroomOwnerMessagesEnabled
    case workroomChatMarkStyle
    case remoteAccessEnabled
    case remoteHostedEnrollmentEnabled
    case remoteNotificationMacActivityWindow
    case remoteHostedServiceEnvironment
    case remoteAccessDoorMigration
    case remoteAccessPublicChannelMigration
    case remoteAccessTailscaleEnabled
    case remoteAccessTailscaleServeEnabled
    case remoteAccessListenerPort
    case remoteViewportLeaseGraceSeconds
    case remoteAccessDoors
    case remoteAccessAdvertisedHostname
    case remoteAccessDiscoveryEnabled
    case secretApprovalsEnabled
    case remoteInputControlDefault
    case remoteAccessKeepAwake
    case phoneReportWorkspace
    case automaticUpdateChecksEnabled
    case automaticAgentUpdatesEnabled
    case updateChannelSubscription
    case preventsIdleSystemSleepWhileAgentsWork
    case workingOrbStyle
    case chatNameMorphStyle
    case chromeFontFamily
    case conversationFontFamily
    case appTextSize
    case showsIPhoneButtonWhenPluggedIn
}

/// The property-list value category a setting persists.
///
/// This is intentionally closed. `UserDefaults` accepts `Any`, but the settings catalogue does
/// not: a definition has to state the exact stored shape before it can supply a default or a
/// validation rule.
enum AppSettingStoredValue: Equatable, Sendable {
    case boolean(Bool)
    case integer(Int)
    case string(String)
    case stringArray([String])
    case stringDictionary([String: String])
    case data(Data)

    var valueType: AppSettingValueType {
        switch self {
        case .boolean: .boolean
        case .integer: .integer
        case .string: .string
        case .stringArray: .stringArray
        case .stringDictionary: .stringDictionary
        case .data: .data
        }
    }

    /// The one deliberate bridge to Foundation's untyped defaults API.
    var propertyListValue: Any {
        switch self {
        case .boolean(let value): value
        case .integer(let value): value
        case .string(let value): value
        case .stringArray(let value): value
        case .stringDictionary(let value): value
        case .data(let value): value
        }
    }
}

enum AppSettingValueType: String, Equatable, Sendable {
    case boolean
    case integer
    case string
    case stringArray
    case stringDictionary
    case data
}

/// How the Swift value becomes a value in the defaults domain.
enum AppSettingEncoding: Equatable, Sendable {
    /// Store the property-list value exactly as supplied.
    case propertyList
    /// Empty is absence; used by optional text overrides and the reusable opening message.
    case removeEmptyString
    /// An empty map is absence so broader sound-choice scopes remain authoritative.
    case removeEmptyCollection
    /// A recoverable Codable envelope owns quarantine and read-back verification.
    case recoverableCodable
}

/// What an absent current key means. Absence is part of the persistence contract: several
/// settings deliberately inherit, consult a legacy key, or ask macOS instead of registering a
/// concrete value.
enum AppSettingAbsenceSemantics: Equatable, Sendable {
    case registered(AppSettingStoredValue)
    case falseValue
    case emptyString
    case emptyCollection
    case inherit
    case systemDefault
    case fallback(String)
    case legacy(settingIdentity: AppSettingIdentity)
}

enum AppSettingValidation: Equatable, Sendable {
    case any
    case allowedStrings(Set<String>)
    case integerRange(ClosedRange<Int>)
    case maximumStringBytes(Int)
    case maximumDataBytes(Int)
    case workspaceNavigatorIdentity(maximumIdentityBytes: Int, maximumDataBytes: Int)

    func accepts(_ value: AppSettingStoredValue) -> Bool {
        switch self {
        case .any:
            return true
        case .allowedStrings(let allowed):
            guard case .string(let value) = value else { return false }
            return allowed.contains(value)
        case .integerRange(let range):
            guard case .integer(let value) = value else { return false }
            return range.contains(value)
        case .maximumStringBytes(let maximum):
            guard case .string(let value) = value else { return false }
            return value.utf8.count <= maximum
        case .maximumDataBytes(let maximum):
            guard case .data(let value) = value else { return false }
            return value.count <= maximum
        case .workspaceNavigatorIdentity(_, let maximumDataBytes):
            guard case .data(let value) = value else { return false }
            return value.count <= maximumDataBytes
        }
    }
}

enum AppSettingChangeNotification: Equatable, Sendable {
    case appSettingsChanged
    case none
}

enum AppSettingRemotePolicy: Equatable, Sendable {
    /// Neither metadata nor value crosses a remote boundary.
    case hidden
    /// `list_settings` may describe the row, but never disclose or mutate its value.
    case catalogueOnly
    /// An authenticated owner endpoint may mutate the value through its application interface.
    case ownerMutable
}

struct AppSettingPersistence: Equatable, Sendable {
    let key: String
    let valueType: AppSettingValueType
    let encoding: AppSettingEncoding
    let absence: AppSettingAbsenceSemantics
    let validation: AppSettingValidation
}

struct AppSettingPresentation: Equatable, Sendable {
    let pageID: String
    let catalogueOrder: Int
    let section: String?
    let rowAnchor: String
    let searchTerms: [String]
}

/// One stable setting contract. Page navigation and search consume `presentations`; persistence,
/// migrations and defaults consume `persistence`; remote adapters consume `remotePolicy`.
struct AppSettingDefinition: Equatable, Sendable {
    let identity: String
    let persistence: AppSettingPersistence?
    let presentations: [AppSettingPresentation]
    let notification: AppSettingChangeNotification
    let remotePolicy: AppSettingRemotePolicy
}

/// A Swift type that has one exact property-list representation.
protocol AppSettingValue: Sendable {
    static var appSettingValueType: AppSettingValueType { get }
    static func read(from defaults: UserDefaults, key: String) -> Self?
    static func value(from stored: AppSettingStoredValue) -> Self?
    var storedAppSettingValue: AppSettingStoredValue { get }
}

extension Bool: AppSettingValue {
    static var appSettingValueType: AppSettingValueType { .boolean }

    static func read(from defaults: UserDefaults, key: String) -> Bool? {
        defaults.object(forKey: key) as? Bool
    }

    static func value(from stored: AppSettingStoredValue) -> Bool? {
        guard case .boolean(let value) = stored else { return nil }
        return value
    }

    var storedAppSettingValue: AppSettingStoredValue { .boolean(self) }
}

extension Int: AppSettingValue {
    static var appSettingValueType: AppSettingValueType { .integer }

    static func read(from defaults: UserDefaults, key: String) -> Int? {
        defaults.object(forKey: key) as? Int
    }

    static func value(from stored: AppSettingStoredValue) -> Int? {
        guard case .integer(let value) = stored else { return nil }
        return value
    }

    var storedAppSettingValue: AppSettingStoredValue { .integer(self) }
}

extension String: AppSettingValue {
    static var appSettingValueType: AppSettingValueType { .string }

    static func read(from defaults: UserDefaults, key: String) -> String? {
        defaults.string(forKey: key)
    }

    static func value(from stored: AppSettingStoredValue) -> String? {
        guard case .string(let value) = stored else { return nil }
        return value
    }

    var storedAppSettingValue: AppSettingStoredValue { .string(self) }
}

extension Array: AppSettingValue where Element == String {
    static var appSettingValueType: AppSettingValueType { .stringArray }

    static func read(from defaults: UserDefaults, key: String) -> [String]? {
        defaults.stringArray(forKey: key)
    }

    static func value(from stored: AppSettingStoredValue) -> [String]? {
        guard case .stringArray(let value) = stored else { return nil }
        return value
    }

    var storedAppSettingValue: AppSettingStoredValue { .stringArray(self) }
}

extension Dictionary: AppSettingValue where Key == String, Value == String {
    static var appSettingValueType: AppSettingValueType { .stringDictionary }

    static func read(from defaults: UserDefaults, key: String) -> [String: String]? {
        // Keep healthy siblings when one externally-written dictionary value has the wrong
        // property-list type. This is the pre-existing sound-choice compatibility behavior.
        defaults.dictionary(forKey: key)?.compactMapValues { $0 as? String }
    }

    static func value(from stored: AppSettingStoredValue) -> [String: String]? {
        guard case .stringDictionary(let value) = stored else { return nil }
        return value
    }

    var storedAppSettingValue: AppSettingStoredValue { .stringDictionary(self) }
}

extension Data: AppSettingValue {
    static var appSettingValueType: AppSettingValueType { .data }

    static func read(from defaults: UserDefaults, key: String) -> Data? {
        defaults.data(forKey: key)
    }

    static func value(from stored: AppSettingStoredValue) -> Data? {
        guard case .data(let value) = stored else { return nil }
        return value
    }

    var storedAppSettingValue: AppSettingStoredValue { .data(self) }
}

/// A typed absence contract. The erased semantic is retained for catalogue and migration audits,
/// while the generic value supplies the production read fallback. Consequently a Boolean
/// descriptor cannot be given a String registered default, and an array cannot accidentally use
/// the dictionary empty value.
struct TypedAppSettingAbsence<Value: AppSettingValue>: Sendable {
    let erased: AppSettingAbsenceSemantics
    let value: Value?

    static func registered(_ value: Value) -> Self {
        Self(erased: .registered(value.storedAppSettingValue), value: value)
    }

    static func legacy(_ identity: AppSettingIdentity) -> Self {
        Self(erased: .legacy(settingIdentity: identity), value: nil)
    }
}

extension TypedAppSettingAbsence where Value == Bool {
    static var falseValue: Self { Self(erased: .falseValue, value: false) }
}

extension TypedAppSettingAbsence where Value == String {
    static var emptyString: Self { Self(erased: .emptyString, value: "") }
    static var inherit: Self { Self(erased: .inherit, value: nil) }
    static var systemDefault: Self { Self(erased: .systemDefault, value: nil) }
    static func fallback(_ value: String) -> Self {
        Self(erased: .fallback(value), value: value)
    }
}

extension TypedAppSettingAbsence where Value == [String] {
    static var emptyCollection: Self { Self(erased: .emptyCollection, value: []) }
}

extension TypedAppSettingAbsence where Value == [String: String] {
    static var emptyCollection: Self { Self(erased: .emptyCollection, value: [:]) }
}

extension TypedAppSettingAbsence where Value == Data {
    /// The recoverable Codable owner interprets this semantic fallback before it asks the raw
    /// Data descriptor to read. There is intentionally no fabricated Data default.
    static func recoverableFallback(_ identity: String) -> Self {
        Self(erased: .fallback(identity), value: nil)
    }
}

/// A typed validation contract. Its factories exist only on compatible Value specializations,
/// so a byte-bounded string rule or integer range cannot be attached to the wrong descriptor.
struct TypedAppSettingValidation<Value: AppSettingValue>: Sendable {
    let erased: AppSettingValidation
    private let normalizeValue: @Sendable (Value, Value?) -> Value?

    static var any: Self {
        Self(erased: .any) { value, _ in value }
    }

    func accepts(_ value: Value) -> Bool {
        erased.accepts(value.storedAppSettingValue)
    }

    func normalize(_ value: Value, absenceValue: Value?) -> Value? {
        normalizeValue(value, absenceValue)
    }

    private init(
        erased: AppSettingValidation,
        normalizeValue: @escaping @Sendable (Value, Value?) -> Value?
    ) {
        self.erased = erased
        self.normalizeValue = normalizeValue
    }
}

extension TypedAppSettingValidation where Value == String {
    static func allowedStrings(_ values: Set<String>) -> Self {
        Self(erased: .allowedStrings(values)) { value, _ in
            values.contains(value) ? value : nil
        }
    }

    static func maximumBytes(_ maximum: Int) -> Self {
        Self(erased: .maximumStringBytes(maximum)) { value, _ in
            value.utf8.count <= maximum ? value : nil
        }
    }
}

extension TypedAppSettingValidation where Value == Int {
    static func range(_ range: ClosedRange<Int>) -> Self {
        Self(erased: .integerRange(range)) { value, absenceValue in
            if value <= 0 { return absenceValue }
            return min(max(value, range.lowerBound), range.upperBound)
        }
    }

    /// A range that clamps and honours its own floor.
    ///
    /// `range(_:)` folds any `value <= 0` to the absence value, which is right for a count where
    /// zero is a way of saying "unset" and wrong for a duration where zero is a decision: it
    /// makes "off" unreachable through the key, because writing `0` silently restores the
    /// default. This factory clamps into the stated range and does nothing else, so a floor of
    /// zero means zero.
    static func clampingRange(_ range: ClosedRange<Int>) -> Self {
        Self(erased: .integerRange(range)) { value, _ in
            min(max(value, range.lowerBound), range.upperBound)
        }
    }

    /// A range that refuses rather than clamps.
    ///
    /// Clamping is right for a choice out of a list, where the nearest allowed value is what the
    /// person meant. It is wrong where the number *is* the meaning: `80` clamped to `1024` is a
    /// listener on a port nobody asked for, and the answer to a privileged port is to refuse it
    /// and keep the value that was already working.
    static func refusingRange(_ range: ClosedRange<Int>) -> Self {
        Self(erased: .integerRange(range)) { value, _ in
            range.contains(value) ? value : nil
        }
    }
}

extension TypedAppSettingValidation where Value == Data {
    static func maximumBytes(_ maximum: Int) -> Self {
        Self(erased: .maximumDataBytes(maximum)) { value, _ in
            value.count <= maximum ? value : nil
        }
    }

    static func workspaceNavigatorIdentity(
        maximumIdentityBytes: Int,
        maximumDataBytes: Int
    ) -> Self {
        Self(
            erased: .workspaceNavigatorIdentity(
                maximumIdentityBytes: maximumIdentityBytes,
                maximumDataBytes: maximumDataBytes
            )
        ) { value, _ in
            value.count <= maximumDataBytes ? value : nil
        }
    }
}

/// Typed persistence encoding. Factories for empty-as-absence and recoverable storage exist only
/// for compatible Swift values; the erased encoding is a catalogue projection, not an authored
/// type tag.
struct TypedAppSettingEncoding<Value: AppSettingValue>: Sendable {
    let erased: AppSettingEncoding
    private let shouldRemoveValue: @Sendable (Value) -> Bool

    static var propertyList: Self {
        Self(erased: .propertyList) { _ in false }
    }

    func shouldRemove(_ value: Value) -> Bool {
        shouldRemoveValue(value)
    }

    private init(
        erased: AppSettingEncoding,
        shouldRemoveValue: @escaping @Sendable (Value) -> Bool
    ) {
        self.erased = erased
        self.shouldRemoveValue = shouldRemoveValue
    }
}

extension TypedAppSettingEncoding where Value == String {
    static var removeEmpty: Self {
        Self(erased: .removeEmptyString, shouldRemoveValue: \.isEmpty)
    }
}

extension TypedAppSettingEncoding where Value == [String] {
    static var removeEmpty: Self {
        Self(erased: .removeEmptyCollection, shouldRemoveValue: \.isEmpty)
    }
}

extension TypedAppSettingEncoding where Value == [String: String] {
    static var removeEmpty: Self {
        Self(erased: .removeEmptyCollection, shouldRemoveValue: \.isEmpty)
    }
}

extension TypedAppSettingEncoding where Value == Data {
    static var recoverableCodable: Self {
        Self(erased: .recoverableCodable) { _ in false }
    }
}

/// The authored production contract for one persisted setting.
///
/// `Value` determines the stored value type. Identity, key, typed absence/default, typed
/// validation, encoding, notification, presentations, and remote policy are supplied here once;
/// `definition` is the erased projection consumed by catalogue-only clients.
struct AppSettingDescriptor<Value: AppSettingValue>: Sendable {
    let identity: AppSettingIdentity
    let persistenceKey: String
    let encoding: TypedAppSettingEncoding<Value>
    let absence: TypedAppSettingAbsence<Value>
    let validation: TypedAppSettingValidation<Value>
    let notification: AppSettingChangeNotification
    let presentations: [AppSettingPresentation]
    let remotePolicy: AppSettingRemotePolicy

    init(
        identity: AppSettingIdentity,
        persistenceKey: String,
        absence: TypedAppSettingAbsence<Value>,
        validation: TypedAppSettingValidation<Value> = .any,
        encoding: TypedAppSettingEncoding<Value> = .propertyList,
        notification: AppSettingChangeNotification = .appSettingsChanged,
        presentations: [AppSettingPresentation] = [],
        remotePolicy: AppSettingRemotePolicy? = nil
    ) {
        self.identity = identity
        self.persistenceKey = persistenceKey
        self.absence = absence
        self.validation = validation
        self.encoding = encoding
        self.notification = notification
        self.presentations = presentations
        self.remotePolicy = remotePolicy
            ?? (presentations.isEmpty ? .hidden : .catalogueOnly)
    }

    var definition: AppSettingDefinition {
        AppSettingDefinition(
            identity: identity.rawValue,
            persistence: AppSettingPersistence(
                key: persistenceKey,
                valueType: Value.appSettingValueType,
                encoding: encoding.erased,
                absence: absence.erased,
                validation: validation.erased
            ),
            presentations: presentations,
            notification: notification,
            remotePolicy: remotePolicy
        )
    }

    func read(from defaults: UserDefaults) -> Value? {
        if let value = Value.read(from: defaults, key: persistenceKey),
           let normalized = validation.normalize(value, absenceValue: absence.value) {
            return normalized
        }
        return absence.value
    }

    func accepts(_ value: Value) -> Bool {
        validation.accepts(value)
    }

    /// Persists a validated value and applies this setting's declared notification policy.
    /// Invalid input is fail-closed: the previous durable value remains in place and observers
    /// are not told a change occurred.
    @discardableResult
    func write(
        _ value: Value,
        to defaults: UserDefaults,
        notifying: Bool = true
    ) -> Bool {
        guard let normalized = validation.normalize(value, absenceValue: absence.value) else {
            return false
        }
        if encoding.shouldRemove(normalized) {
            defaults.removeObject(forKey: persistenceKey)
        } else {
            defaults.set(normalized.storedAppSettingValue.propertyListValue, forKey: persistenceKey)
        }
        postChangeIfNeeded(notifying: notifying)
        return true
    }

    func remove(from defaults: UserDefaults, notifying: Bool = true) {
        defaults.removeObject(forKey: persistenceKey)
        postChangeIfNeeded(notifying: notifying)
    }

    func containsValue(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: persistenceKey) != nil
    }

    /// Applies the descriptor's notification policy after a specialised persistence adapter
    /// has durably committed the value. Most settings use `write`; recoverable Codable stores
    /// use this handoff so notification policy still has one owner.
    func notifyChange() {
        postChangeIfNeeded(notifying: true)
    }

    fileprivate func applyRemoteMutation(
        _ storedValue: AppSettingStoredValue,
        defaults: UserDefaults
    ) -> AppSettingRemoteMutationResult {
        guard let value = Value.value(from: storedValue), write(value, to: defaults) else {
            return .invalidValue
        }
        return .applied
    }

    private func postChangeIfNeeded(notifying: Bool) {
        guard notifying, notification == .appSettingsChanged else { return }
        NotificationCenter.default.post(AppSettingsDidChange(changedSetting: identity.rawValue))
    }
}

/// A heterogeneous reference to an authored typed descriptor. It copies no setting metadata:
/// both its catalogue definition and remote writer are projections of the descriptor supplied
/// at initialization.
struct AnyAppSettingDescriptor: Sendable {
    let identity: AppSettingIdentity
    let definition: AppSettingDefinition
    private let remoteWriter: @Sendable (AppSettingStoredValue, UserDefaults) -> AppSettingRemoteMutationResult

    init<Value>(_ descriptor: AppSettingDescriptor<Value>) {
        identity = descriptor.identity
        definition = descriptor.definition
        remoteWriter = { value, defaults in
            descriptor.applyRemoteMutation(value, defaults: defaults)
        }
    }

    func applyRemoteMutation(
        _ value: AppSettingStoredValue,
        defaults: UserDefaults
    ) -> AppSettingRemoteMutationResult {
        remoteWriter(value, defaults)
    }
}

enum AppSettingRemoteMutationResult: Equatable {
    case applied
    case unknownSetting
    case notMutable
    case invalidValue
}

/// The single authored inventory for app settings.
///
/// Each persisted setting is authored once as a typed descriptor. The heterogeneous registry
/// below only references those declarations, and `all` erases them for catalogue consumers.
enum AppSettingDefinitions {
    // MARK: Typed Persisted Descriptors

    static let defaultAgentKind = AppSettingDescriptor<String>(
        identity: .defaultAgentKind,
        persistenceKey: NewChatDefaults.agentPersistenceKey,
        absence: .registered(AgentDefaults.defaultKind.rawValue),
        validation: .allowedStrings(Set(AgentKind.allCases.map(\.rawValue))),
        presentations: [row("chats", 0, "New Chats", "New sessions use",
                            ["agent", "Claude Code", "Codex"])]
    )
    static let githubAppClientID = AppSettingDescriptor<String>(
        identity: .githubAppClientID,
        persistenceKey: "githubAppClientID",
        absence: .emptyString,
        validation: .maximumBytes(1_024),
        presentations: [row("github", 0, "GitHub App", "Client ID",
                            ["client ID", "device flow", "connect", "app"])]
    )
    static let restoresLastSession = AppSettingDescriptor<Bool>(
        identity: .restoresLastSession,
        persistenceKey: SelectedSessionRestorePreference.key,
        absence: .registered(SelectedSessionRestorePreference.defaultValue),
        presentations: [row("general", 0, "Startup", "Reopen the last session at launch",
                            ["relaunch", "restore", "startup"])]
    )
    static let restoresRunningSessions = AppSettingDescriptor<Bool>(
        identity: .restoresRunningSessions,
        persistenceKey: SessionRestoreDefaults.legacyRunningSessionsKey,
        absence: .registered(true)
    )
    static let sessionRestorePolicy = AppSettingDescriptor<String>(
        identity: .sessionRestorePolicy,
        persistenceKey: SessionRestoreDefaults.policyKey,
        absence: .legacy(.restoresRunningSessions),
        validation: .allowedStrings(Set(SessionRestorePolicy.allCases.map(\.rawValue))),
        presentations: [row("general", 1, "Startup", "Bring back at launch",
                            ["reopen", "resume automatically", "running at quit", "restore"])]
    )
    static let sessionRestoreWindowDays = AppSettingDescriptor<Int>(
        identity: .sessionRestoreWindowDays,
        persistenceKey: SessionRestoreDefaults.windowDaysKey,
        absence: .registered(SessionRestoreDefaults.windowDays),
        validation: .range((SessionRestoreDefaults.windowDayChoices.first ?? 1)...(SessionRestoreDefaults.windowDayChoices.last ?? 30)),
        presentations: [row("general", 2, "Idle Agents", "Stop idle agents after",
                            ["recently used", "days", "dormant", "process retention"])]
    )
    static let sessionRestoreLimit = AppSettingDescriptor<Int>(
        identity: .sessionRestoreLimit,
        persistenceKey: SessionRestoreDefaults.limitKey,
        absence: .registered(SessionRestoreDefaults.limit),
        validation: .range((SessionRestoreDefaults.limitChoices.first ?? 4)...(SessionRestoreDefaults.limitChoices.last ?? 32)),
        presentations: [row("general", 3, "Idle Agents", "Keep idle agents running",
                            ["restore limit", "process limit", "warm agents"])]
    )
    /// Off by default: each pinned session becomes an agent process for as long as Threading
    /// runs. See `SessionKeepAwakeCoordinator`.
    static let keepsPinnedSessionsAwake = AppSettingDescriptor<Bool>(
        identity: .keepsPinnedSessionsAwake,
        persistenceKey: "keepsPinnedSessionsAwake",
        absence: .registered(false),
        presentations: [row("general", 4, "Idle Agents", "Keep pinned sessions running",
                            ["pinned", "pin", "awake", "keep alive", "always running",
                             "restart", "relaunch", "startup"])]
    )
    static let newChatOpeningPrefix = AppSettingDescriptor<String>(
        identity: .newChatOpeningPrefix,
        persistenceKey: NewChatDefaults.openingPrefixPersistenceKey,
        absence: .emptyString,
        validation: .maximumBytes(NewChatDefaults.openingTextMaximumBytes),
        encoding: .removeEmpty,
        presentations: [row("chats", 4, "Opening Message", "Before the task you write",
                            ["first message", "instructions", "opening message", "prefix",
                             "prepend"])]
    )
    /// The historical key is the suffix's: this setting shipped alone, before the prefix
    /// existed, and a stored instruction is not worth losing to a tidier spelling.
    static let newChatOpeningSuffix = AppSettingDescriptor<String>(
        identity: .newChatOpeningSuffix,
        persistenceKey: NewChatDefaults.openingSuffixPersistenceKey,
        absence: .emptyString,
        validation: .maximumBytes(NewChatDefaults.openingTextMaximumBytes),
        encoding: .removeEmpty,
        presentations: [row("chats", 5, "Opening Message", "After the task you write",
                            ["first message", "instructions", "opening message", "suffix",
                             "append", "add to every new chat"])]
    )

    // Migration-only identities remain typed descriptors so migrations never duplicate a
    // retired key or marker spelling.
    static let legacyClosingConfirmation = AppSettingDescriptor<Bool>(
        identity: .legacyClosingConfirmation,
        persistenceKey: "confirmsBeforeClosingRunningSession",
        absence: .registered(true),
        notification: .none
    )
    static let suppressedConfirmations = AppSettingDescriptor<[String]>(
        identity: .suppressedConfirmations,
        persistenceKey: "suppressedConfirmations",
        absence: .emptyCollection
    )
    static let hiddenNotices = AppSettingDescriptor<[String]>(
        identity: .hiddenNotices,
        persistenceKey: "hiddenNotices",
        absence: .emptyCollection,
        presentations: [row("general", 5, "Confirmations", "Hidden extension messages",
                            ["notices"])]
    )
    static let closingConfirmationMigration = AppSettingDescriptor<Bool>(
        identity: .closingConfirmationMigration,
        persistenceKey: "didMigrateClosingConfirmation",
        absence: .falseValue,
        notification: .none
    )

    static let usesAgentTitleInSidebar = AppSettingDescriptor<Bool>(
        identity: .usesAgentTitleInSidebar,
        persistenceKey: "usesTerminalTitleInSidebar",
        absence: .registered(true),
        presentations: [row("sidebar", 9, "Names & Icons", "Name sessions after the agent's own title",
                            ["naming", "rename"])]
    )
    static let groupsSessionsByBranch = AppSettingDescriptor<Bool>(
        identity: .groupsSessionsByBranch,
        persistenceKey: "groupsSessionsByBranch",
        absence: .registered(true),
        presentations: [row("sidebar", 3, "Layout", "Group sessions by branch", ["branch"])]
    )
    static let groupsLoneBranches = AppSettingDescriptor<Bool>(
        identity: .groupsLoneBranches,
        persistenceKey: "groupsLoneBranches",
        absence: .registered(true)
    )
    static let compactsSidebarTree = AppSettingDescriptor<Bool>(
        identity: .compactsSidebarTree,
        persistenceKey: "compactsSidebarTree",
        absence: .falseValue,
        presentations: [row("sidebar", 5, "Layout", "Compact tree",
                            ["indentation", "sidebar density"])]
    )
    static let followsCheckoutBranch = AppSettingDescriptor<Bool>(
        identity: .followsCheckoutBranch,
        persistenceKey: "followsCheckoutBranch",
        absence: .registered(true),
        presentations: [row("sidebar", 4, "Layout", "Follow the checkout's branch",
                            ["branch", "checkout"])]
    )
    /// Recent activity by default — the order the iPhone app lists chats in — so the chat
    /// worked on last is at the top of its project on both. The raw value is the persisted wire.
    static let sidebarSessionOrder = AppSettingDescriptor<String>(
        identity: .sidebarSessionOrder,
        persistenceKey: "sidebarSessionOrder",
        absence: .fallback("recentActivity"),
        validation: .allowedStrings(Set(SidebarSessionOrder.allCases.map(\.rawValue))),
        presentations: [row("sidebar", 0, "Order", "Sort sessions by",
                            ["order", "sort", "recent", "newest", "sidebar"])]
    )
    static let sidebarSessionOrderIsReversed = AppSettingDescriptor<Bool>(
        identity: .sidebarSessionOrderIsReversed,
        persistenceKey: "sidebarSessionOrderIsReversed",
        absence: .falseValue,
        presentations: [row("sidebar", 1, "Order", "Sort direction",
                            ["reverse", "invert", "newest first", "oldest first"])]
    )
    static let previewsSidebarChats = AppSettingDescriptor<Bool>(
        identity: .previewsSidebarChats,
        persistenceKey: "previewsSidebarChats",
        absence: .registered(true),
        presentations: [row("sidebar", 2, "Layout", "Show five chats per project",
                            ["collapse", "show more", "long projects", "sidebar"])]
    )
    static let nativeSidebarGroupByFact = AppSettingDescriptor<String>(
        identity: .nativeSidebarGroupByFact,
        persistenceKey: "nativeSidebarGroupByFact",
        absence: .inherit,
        validation: .maximumBytes(160),
        notification: .none
    )
    static let nativeSidebarSortByFact = AppSettingDescriptor<String>(
        identity: .nativeSidebarSortByFact,
        persistenceKey: "nativeSidebarSortByFact",
        absence: .inherit,
        validation: .maximumBytes(160),
        notification: .none
    )
    static let promptReturnKey = AppSettingDescriptor<String>(
        identity: .promptReturnKey,
        persistenceKey: "promptReturnKey",
        absence: .fallback("matchesComposer"),
        validation: .allowedStrings(Set(PromptReturnKey.allCases.map(\.rawValue))),
        presentations: [row("keyboard", 0, "Composer", "When writing a prompt, press Return to",
                            ["return", "enter", "send", "new line"])]
    )

    static let discoversProjectIcons = AppSettingDescriptor<Bool>(
        identity: .discoversProjectIcons,
        persistenceKey: "discoversProjectIcons",
        absence: .registered(true),
        presentations: [row("sidebar", 10, "Names & Icons", "Discover project icons",
                            ["project icons", "favicon"])]
    )
    static let discoversAccountAvatars = AppSettingDescriptor<Bool>(
        identity: .discoversAccountAvatars,
        persistenceKey: "discoversAccountAvatars",
        absence: .registered(true),
        presentations: [row("sidebar", 11, "Names & Icons", "Discover account avatars",
                            ["account avatars", "Gravatar"])]
    )
    static let harmonizesTerminalBackgrounds = AppSettingDescriptor<Bool>(
        identity: .harmonizesTerminalBackgrounds,
        persistenceKey: "harmonizesTerminalBackgrounds",
        absence: .registered(true),
        presentations: [row("profiles", 3, "Text & Colour", "Keep backgrounds in tune with the theme",
                            ["background", "colour", "colors"])]
    )
    static let agentsUseTerminalPalette = AppSettingDescriptor<Bool>(
        identity: .agentsUseTerminalPalette,
        persistenceKey: "agentsUseTerminalPalette",
        absence: .registered(true),
        presentations: [row("profiles", 4, "Text & Colour", "Agents use the theme's colours",
                            ["Claude", "TUI", "ANSI", "palette", "colour", "colors", "theme"])]
    )
    static let playsThemeMotion = AppSettingDescriptor<Bool>(
        identity: .playsThemeMotion,
        persistenceKey: "playsThemeMotion",
        absence: .registered(true),
        presentations: [row("motion", 0, "Animations", "Theme animations",
                            ["animation", "motion", "particles", "bubbles", "transition"])]
    )
    static let playsThemeSounds = AppSettingDescriptor<Bool>(
        identity: .playsThemeSounds,
        persistenceKey: "playsThemeSounds",
        absence: .registered(true),
        presentations: [row("themes", 3, "App", "Theme sounds",
                            ["sound", "audio", "moments", "bark"])]
    )
    static let convertsDroppedImages = AppSettingDescriptor<Bool>(
        identity: .convertsDroppedImages,
        persistenceKey: "convertsDroppedImages",
        absence: .registered(true),
        presentations: [row("profiles", 7, "Behaviour",
                            "Convert dropped images agents can't open",
                            ["dropped images", "HEIC", "TIFF"])]
    )
    static let copiesTerminalSelection = AppSettingDescriptor<Bool>(
        identity: .copiesTerminalSelection,
        persistenceKey: "copiesTerminalSelection",
        absence: .falseValue,
        presentations: [row("profiles", 6, "Behaviour",
                            "Copy selected text to the clipboard",
                            ["copy on select", "clipboard", "terminal selection"])]
    )

    static let notifiesOnAttention = AppSettingDescriptor<Bool>(
        identity: .notifiesOnAttention,
        persistenceKey: "notifiesOnAttention",
        absence: .registered(true),
        presentations: [row("notifications", 0, "Alerts", "Notify when a session needs you",
                            ["notifications", "alerts", "needs attention"])]
    )
    static let disabledAttentionAlerts = AppSettingDescriptor<[String]>(
        identity: .disabledAttentionAlerts,
        persistenceKey: "disabledAttentionAlerts",
        absence: .emptyCollection
    )
    static let notifiesOnBankedReset = AppSettingDescriptor<Bool>(
        identity: .notifiesOnBankedReset,
        persistenceKey: "notifiesOnBankedReset",
        absence: .registered(true),
        presentations: [row("notifications", 3, "Usage resets", "Notify when a banked reset arrives",
                            ["Claude", "Codex", "Fable", "reset credits", "banked"])]
    )
    static let notifiesOnUsageWindowReset = AppSettingDescriptor<Bool>(
        identity: .notifiesOnUsageWindowReset,
        persistenceKey: "notifiesOnUsageWindowReset",
        absence: .registered(true),
        presentations: [row("notifications", 4, "Usage resets", "Notify when a usage window resets",
                            ["Claude", "Codex", "weekly", "5-hour", "quota"])]
    )
    static let usageResetNotificationMinimumPercent = AppSettingDescriptor<Int>(
        identity: .usageResetNotificationMinimumPercent,
        persistenceKey: "usageResetNotificationMinimumPercent",
        absence: .registered(0),
        validation: .range(0...100),
        presentations: [row("notifications", 5, "Usage resets", "Window usage before reset",
                            ["reset threshold", "85%", "exhausted"])]
    )
    static let legacyPlaysAttentionAlertSound = AppSettingDescriptor<Bool>(
        identity: .legacyPlaysAttentionAlertSound,
        persistenceKey: "playsAttentionAlertSound",
        absence: .falseValue,
        notification: .none
    )
    static let attentionAlertSound = AppSettingDescriptor<String>(
        identity: .attentionAlertSound,
        persistenceKey: "attentionAlertSound",
        absence: .systemDefault,
        presentations: [row("notifications", 1, "Alerts", "Alert sound",
                            ["sound", "alerts", "notifications"])]
    )
    static let terminalBellSound = AppSettingDescriptor<String>(
        identity: .terminalBellSound,
        persistenceKey: "terminalBellSound",
        absence: .systemDefault,
        presentations: [row("notifications", 6, "Terminal Bell", "Bell sound",
                            ["bell", "beep", "terminal bell", "alert sound"])]
    )
    static let soundEventChoices = AppSettingDescriptor<[String: String]>(
        identity: .soundEventChoices,
        persistenceKey: "soundEventChoices",
        absence: .emptyCollection,
        encoding: .removeEmpty,
        presentations: [
            row("notifications", 2, "Alerts", "Sounds for each alert",
                ["custom sounds", "per-event sounds", "customize events", "override"]),
            row("notifications", 7, "Terminal Bell", "Sounds for each bell",
                ["custom sounds", "beep", "override"])
        ]
    )
    static let showsHiddenProjects = AppSettingDescriptor<Bool>(
        identity: .showsHiddenProjects, persistenceKey: "showsHiddenProjects", absence: .falseValue
    )
    static let unhidesProjectsOnWriting = AppSettingDescriptor<Bool>(
        identity: .unhidesProjectsOnWriting, persistenceKey: "unhidesProjectsOnWriting",
        absence: .falseValue,
        presentations: [row("sidebar", 6, "Layout", "Unhide projects when writing in their chats",
                            ["hidden projects", "show hidden", "auto unhide"])]
    )
    static let autoHidesInactiveProjects = AppSettingDescriptor<Bool>(
        identity: .autoHidesInactiveProjects, persistenceKey: "autoHidesInactiveProjects",
        absence: .falseValue,
        presentations: [row("sidebar", 7, "Layout", "Auto-hide inactive projects",
                            ["hide projects", "inactivity", "automatic", "days"])]
    )
    static let projectAutoHideDays = AppSettingDescriptor<Int>(
        identity: .projectAutoHideDays, persistenceKey: "projectAutoHideDays",
        absence: .registered(ProjectAutoHideDefaults.days),
        validation: .refusingRange(ProjectAutoHideDefaults.dayRange),
        presentations: [row("sidebar", 8, "Layout", "Days without activity",
                            ["auto-hide", "inactivity", "days", "hidden projects"])]
    )

    static let silencesAllSounds = AppSettingDescriptor<Bool>(
        identity: .silencesAllSounds,
        persistenceKey: "silencesAllSounds",
        absence: .falseValue,
        presentations: [row("notifications", 8, "Silence", "Silence every sound",
                            ["silence", "silence sounds", "mute"])]
    )

    static let disabledAttachmentDetectionAgentKinds = AppSettingDescriptor<[String]>(
        identity: .disabledAttachmentDetectionAgentKinds,
        persistenceKey: AttachmentDetectionPreferences.disabledAgentKindsKey,
        absence: .emptyCollection
    )
    static let includesAttachmentsOutsideProject = AppSettingDescriptor<Bool>(
        identity: .includesAttachmentsOutsideProject,
        persistenceKey: AttachmentDetectionPreferences.includesOutsideProjectKey,
        absence: .falseValue,
        presentations: [row("chats", 6, "Attachments",
                            "Include files outside the project", ["attachments"])]
    )
    static let capturesPageBeforeAgentActions = AppSettingDescriptor<Bool>(
        identity: .capturesPageBeforeAgentActions,
        persistenceKey: "capturesPageBeforeAgentActions",
        absence: .falseValue,
        presentations: [row("chats", 7, "Attachments",
                            "Keep the page as it was before each agent action",
                            ["attachments", "browser"])]
    )
    /// Whether a trusted iPhone on a cable puts the iPhone button in the pane header. Off, the
    /// button appears only while a phone is on screen in the chat's panel, so a phone that is
    /// only charging leaves the header alone.
    ///
    /// No Settings row: it is switched where the button is, from the button's own secondary
    /// click and from the View menu, and the View menu is the way back while the button is
    /// gone. See `PaneHeaderIPhoneControl`.
    static let showsIPhoneButtonWhenPluggedIn = AppSettingDescriptor<Bool>(
        identity: .showsIPhoneButtonWhenPluggedIn,
        persistenceKey: "showsIPhoneButtonWhenPluggedIn",
        absence: .registered(true)
    )
    /// Where a new managed workspace's checkout is made. See `ManagedWorkspaceLocation`.
    static let managedWorkspaceLocation = AppSettingDescriptor<String>(
        identity: .managedWorkspaceLocation,
        persistenceKey: "managedWorkspaceLocation",
        absence: .registered(ManagedWorkspaceLocation.besideRepository.rawValue),
        validation: .allowedStrings(Set(ManagedWorkspaceLocation.allCases.map(\.rawValue))),
        presentations: [row("chats", 8, "Isolated Worktrees", "New isolated worktrees go",
                            ["worktree", "managed worktree", "workspace", "isolated",
                             "folder", "location", "beside the repository", "Application Support"])]
    )
    static let sessionCheckoutAuthorityPolicy = AppSettingDescriptor<String>(
        identity: .sessionCheckoutAuthorityPolicy,
        persistenceKey: "sessionCheckoutAuthorityPolicy",
        absence: .registered(SessionCheckoutAuthorityPolicy.allowExplicitRequests.rawValue),
        validation: .allowedStrings(Set(SessionCheckoutAuthorityPolicy.allCases.map(\.rawValue))),
        presentations: [row(
            "tools", 0, "Project", "Agents may move chats between checkouts",
            ["checkout", "worktree", "move chat", "project", "approval"]
        )]
    )
    static let checkoutNoticesMuted = AppSettingDescriptor<Bool>(
        identity: .checkoutNoticesMuted,
        persistenceKey: "checkoutNoticesMuted",
        absence: .falseValue
    )
    static let disabledToolGroupIDs = AppSettingDescriptor<[String]>(
        identity: .disabledToolGroupIDs,
        persistenceKey: "disabledToolGroupIDs",
        absence: .emptyCollection
    )
    static let usesContainedExtensionLauncher = AppSettingDescriptor<Bool>(
        identity: .usesContainedExtensionLauncher,
        persistenceKey: "usesContainedExtensionLauncher",
        absence: .falseValue
    )
    /// Whether a launch addresses Threading's tool channel through the stdio bridge.
    ///
    /// Behavioural rather than presented: no `presentations`, so `remotePolicy` resolves to
    /// `.hidden` and this produces no Settings row and does not cross to the phone's mirror.
    /// `defaults write codes.threading mcpStdioBridgeEnabled -bool true` turns it on.
    ///
    /// **Off by default on purpose, and only for now.** The bridge is rollout step 2 of
    /// `docs/feature-drafts/durable-sessions.md` (§3c, §9): the shim ships behind a setting with
    /// HTTP still available as the fallback while it settles, and the TCP endpoint retires in
    /// step 3 once the bridge is the default and nothing launches against the port. Until then
    /// the two forms have to be reachable side by side, and the person choosing between them is
    /// whoever is testing the rollout — which is exactly the shape of a hidden key.
    static let usesMCPStdioBridge = AppSettingDescriptor<Bool>(
        identity: .usesMCPStdioBridge,
        persistenceKey: "mcpStdioBridgeEnabled",
        absence: .falseValue
    )
    /// Developer diagnostic overlay. Debug builds show it by default; installed Release builds
    /// require `defaults write codes.threading showsMainThreadStallHUD -bool true` and a relaunch.
    /// This is local to the Mac and has no Settings row or remote mutation route.
#if DEBUG
    private static let stallHUDDefault: TypedAppSettingAbsence<Bool> = .registered(true)
#else
    private static let stallHUDDefault: TypedAppSettingAbsence<Bool> = .falseValue
#endif
    static let showsMainThreadStallHUD = AppSettingDescriptor<Bool>(
        identity: .showsMainThreadStallHUD,
        persistenceKey: "showsMainThreadStallHUD",
        absence: stallHUDDefault,
        notification: .none
    )
    /// Whether a session's PTY may live in the `threading-ptyd` background host.
    ///
    /// Behavioural rather than presented: no `presentations`, so `remotePolicy` resolves to
    /// `.hidden` and this produces no Settings row and does not cross to the phone's mirror.
    /// `defaults write codes.threading ptyHostEnabled -bool true` turns it on.
    ///
    /// **Off by default, and it must stay off.** §9 step 4 of
    /// `docs/feature-drafts/durable-sessions.md` ships the host behind a setting, and there is a
    /// second, harder gate on top of it: the daemon is a launchd agent, not a supervised child of
    /// Threading, and macOS attributes file access by *directly spawned, supervised* children
    /// (`permissions.md`). Whether an agent spawned by the daemon inherits Threading's TCC grants
    /// is unanswerable on the machine this was written on — `csrutil status` is disabled there, so
    /// every arm of the experiment passed trivially. Until R1/P4 of the PTY-host design has been
    /// run on a **SIP-enabled** Mac and the answer written into `permissions.md`, turning this on
    /// by default risks agents that silently cannot read the user's files. Off is the only
    /// defensible default until then.
    ///
    /// **Presented on the Advanced page only, and `.catalogueOnly` by construction.** The switch
    /// stopped being a `defaults write` when the Background Sessions section landed: a feature
    /// whose whole point is work with no window has to be findable, and a key nothing names is a
    /// key nobody can turn off either. Omitting `remotePolicy` is deliberate — a presented
    /// descriptor resolves to `.catalogueOnly`, so `list_settings` may describe the row and
    /// neither the phone nor an agent can read or move the value. `.ownerMutable` would open the
    /// remote `PATCH`, and starting a background daemon on somebody's Mac from a phone is not a
    /// thing this switch is going to do.
    static let ptyHostEnabled = AppSettingDescriptor<Bool>(
        identity: .ptyHostEnabled,
        persistenceKey: "ptyHostEnabled",
        absence: .falseValue,
        presentations: [row(
            "advanced", 2, "Background Sessions", "Background host",
            ["PTY", "daemon", "background", "durable", "keep running", "threading-ptyd"]
        )]
    )
    /// The directory holding `arm64/threading-ptyd` and `amd64/threading-ptyd`, as
    /// `scripts/test-ptyd-linux.sh` writes them under `build/linux`. Hidden, and only ever able to
    /// make preparing a remote host *fail* when wrong: which project runs where is
    /// `Project.executionHost`, shown in the sidebar. Bundling the binaries in the app replaces it.
    static let developerRemoteHostBinaryDirectory = AppSettingDescriptor<String>(
        identity: .developerRemoteHostBinaryDirectory,
        persistenceKey: "developerRemoteHostBinaryDirectory",
        absence: .emptyString,
        validation: .maximumBytes(4_096)
    )
    /// Whether every shell and agent Threading launches gets its command-line tools on `PATH`.
    ///
    /// Off by default, because it changes the `PATH` of every child the app starts and that is
    /// not something to do to somebody's terminal without being asked. On, it prepends the shim
    /// directory — never replaces `PATH` — so `threading-ptyd` works inside Threading's own
    /// terminals and the shell drawer with no profile edit, while every other command resolves
    /// exactly as it did. The composition itself is `AgentEnvironment.applyingCommandLineTools`.
    ///
    /// **Presented, and `.catalogueOnly` by construction.** Omitting `remotePolicy` is
    /// deliberate for the reason the switch above it gives: `list_settings` may describe the row,
    /// and neither the phone nor an agent can read or move the value. Changing what is on the
    /// `PATH` of every process this Mac's agents run is not a remote `PATCH`.
    static let prependsCommandLineToolsToPATH = AppSettingDescriptor<Bool>(
        identity: .prependsCommandLineToolsToPATH,
        persistenceKey: "prependsCommandLineToolsToPATH",
        absence: .falseValue,
        presentations: [row(
            "advanced", 5, "Background Sessions", "Tools in Threading's terminals",
            ["PATH", "command line", "CLI", "terminal", "threading-ptyd", "shell"]
        )]
    )
    static let workspaceNavigatorSelection = AppSettingDescriptor<Data>(
        identity: .workspaceNavigatorSelection,
        persistenceKey: "workspaceNavigatorSelection",
        absence: .recoverableFallback("native"),
        validation: .workspaceNavigatorIdentity(
            maximumIdentityBytes: 1_024,
            maximumDataBytes: 65_536
        ),
        encoding: .recoverableCodable
    )
    static let sourceControlProviderConnections = AppSettingDescriptor<Data>(
        identity: .sourceControlProviderConnections,
        persistenceKey: "sourceControlProviderConnections",
        absence: .recoverableFallback("empty"),
        validation: .maximumBytes(256 * 1024),
        encoding: .recoverableCodable
    )

    static let reportsClaudeLifecycleEvents = AppSettingDescriptor<Bool>(
        identity: .reportsClaudeLifecycleEvents,
        persistenceKey: "reportsClaudeLifecycleEvents",
        absence: .registered(true),
        presentations: [row("integration", 0, "Claude Code",
                            "Report Claude turn and subagent activity", ["hooks"])]
    )
    static let installsCodexHooks = AppSettingDescriptor<Bool>(
        identity: .installsCodexHooks,
        persistenceKey: "installsCodexHooks",
        absence: .falseValue,
        presentations: [row("integration", 4, "Codex", "Report Codex turn boundaries",
                            ["Codex hooks", "hooks.json"])]
    )
    static let readsClaudeLoginFromKeychain = AppSettingDescriptor<Bool>(
        identity: .readsClaudeLoginFromKeychain,
        persistenceKey: "readsClaudeLoginFromKeychain",
        absence: .falseValue,
        presentations: [row("privacy", 4, "Stored Credentials",
                            "Live usage from your Claude login", ["keychain", "usage"])]
    )
    static let suppressesClaudeStatusLine = AppSettingDescriptor<Bool>(
        identity: .suppressesClaudeStatusLine,
        persistenceKey: "suppressesClaudeStatusLine",
        absence: .falseValue,
        presentations: [row("integration", 1, "Claude Code",
                            "Hide Claude's status line in Threading terminals", ["status line"])]
    )
    static let bypassesCodexHookTrust = AppSettingDescriptor<Bool>(
        identity: .bypassesCodexHookTrust,
        persistenceKey: "bypassesCodexHookTrust",
        absence: .falseValue,
        presentations: [row("integration", 5, "Codex", "Skip Codex hook review", ["hooks"])]
    )
    static let claudeRemoteControl = AppSettingDescriptor<String>(
        identity: .claudeRemoteControl,
        persistenceKey: "claudeRemoteControl",
        absence: .fallback("followClaude"),
        validation: .allowedStrings(Set(ClaudeRemoteControl.allCases.map(\.rawValue))),
        presentations: [row("integration", 2, "Claude Code",
                            "Remote Control for new Claude sessions",
                            ["Claude Remote Control", "claude.ai", "mobile"])]
    )
    static let claudeTerminalRenderer = AppSettingDescriptor<String>(
        identity: .claudeTerminalRenderer,
        persistenceKey: "claudeTerminalRenderer",
        absence: .fallback("terminalScrollback"),
        validation: .allowedStrings(Set(ClaudeTerminalRenderer.allCases.map(\.rawValue))),
        presentations: [row("integration", 3, "Claude Code",
                            "Scrolling in new Claude terminals",
                            ["fullscreen", "alternate screen", "scrollback", "virtual scroll"])]
    )
    static let claudeStartupSpeed = AppSettingDescriptor<String>(
        identity: .claudeStartupSpeed,
        persistenceKey: AgentStartupSpeed.claudePersistenceKey,
        absence: .fallback("agentSetting"),
        validation: .allowedStrings(Set(AgentStartupSpeed.allCases.map(\.rawValue))),
        presentations: [row("chats", 2, "New Chats", "Claude sessions start in",
                            ["fast mode", "standard mode", "credits", "conversation speed"])]
    )
    static let codexStartupSpeed = AppSettingDescriptor<String>(
        identity: .codexStartupSpeed,
        persistenceKey: AgentStartupSpeed.codexPersistenceKey,
        absence: .fallback("agentSetting"),
        validation: .allowedStrings(Set(AgentStartupSpeed.allCases.map(\.rawValue))),
        presentations: [row("chats", 3, "New Chats", "Codex sessions start in",
                            ["service tier", "credits", "conversation speed"])]
    )
    static let defaultPermissionMode = AppSettingDescriptor<String>(
        identity: .defaultPermissionMode,
        persistenceKey: NewChatDefaults.permissionPersistenceKey,
        absence: .inherit,
        validation: .allowedStrings(Set(AgentPermissionMode.allCases.map(\.rawValue))),
        presentations: [row("chats", 1, "New Chats", "New sessions start in",
                            ["permission mode", "ask before"])]
    )

    static let localDiagnosticsEnabled = AppSettingDescriptor<Bool>(
        identity: .localDiagnosticsEnabled,
        persistenceKey: "localDiagnosticsEnabled",
        absence: .falseValue,
        presentations: [row(
            "advanced", 1, "Diagnostics", "Allow paired-iPhone checkups",
            ["iPhone", "device checkup", "diagnostics", "local network", "agent"]
        )]
    )

    /// Whether agents may use Linked Workrooms at all. Off by default: until it is on, the
    /// Workrooms tool group is absent from every session and the portal never listens.
    static let workroomsEnabled = AppSettingDescriptor<Bool>(
        identity: .workroomsEnabled,
        persistenceKey: "workroomsEnabled",
        absence: .falseValue,
        presentations: [row(
            "workrooms", 0, nil, "Ask people outside this Mac",
            ["Linked Workrooms", "domain expert", "questions", "portal", "review"]
        )]
    )

    /// How an opened room reaches its people: the user's own ngrok, or a Cloudflare Quick Tunnel.
    static let workroomTunnelProvider = AppSettingDescriptor<String>(
        identity: .workroomTunnelProvider,
        persistenceKey: "workroomTunnelProvider",
        absence: .fallback(WorkroomTunnelProvider.ngrok.rawValue),
        validation: .allowedStrings(Set(WorkroomTunnelProvider.allCases.map(\.rawValue))),
        presentations: [row(
            "workrooms", 1, "Public Address", "Tunnel",
            ["ngrok", "Cloudflare", "tunnel", "public link", "address"]
        )]
    )

    /// A reserved ngrok domain, so an invitation link outlives a restart. Empty uses whatever
    /// address the ngrok account assigns.
    static let workroomNgrokDomain = AppSettingDescriptor<String>(
        identity: .workroomNgrokDomain,
        persistenceKey: "workroomNgrokDomain",
        absence: .emptyString,
        validation: .maximumBytes(253),
        encoding: .removeEmpty,
        presentations: [row(
            "workrooms", 2, "Public Address", "Reserved domain",
            ["ngrok domain", "static domain", "stable address"]
        )]
    )

    /// Which workroom person is the owner. A session tied to a workroom asks the owner through
    /// `workroom_ask` instead of waiting in its terminal; empty means questions for the owner
    /// still have nowhere to go but the chat.
    static let workroomOwnerHandle = AppSettingDescriptor<String>(
        identity: .workroomOwnerHandle,
        persistenceKey: "workroomOwnerHandle",
        absence: .emptyString,
        validation: .maximumBytes(64),
        encoding: .removeEmpty,
        presentations: [row(
            "workrooms", 3, "People", "Questions for you go to",
            ["owner", "me", "my questions", "ask me", "terminal questions"]
        )]
    )

    /// Whether a workroom person may write to the owner instead of the agent that asked, and an
    /// agent bring the owner in. On by default; off, the person's phone offers only the agent.
    static let workroomOwnerMessagesEnabled = AppSettingDescriptor<Bool>(
        identity: .workroomOwnerMessagesEnabled,
        persistenceKey: "workroomOwnerMessagesEnabled",
        absence: .registered(true),
        presentations: [row(
            "workrooms", 4, "People", "People can write to you",
            ["owner", "me", "message me", "attention", "notify me", "poke"]
        )]
    )

    /// How a chat that asks people questions is drawn in its Workroom pane on this Mac. Each
    /// device chooses for itself; the mark's colour and shape are the same everywhere.
    static let workroomChatMarkStyle = AppSettingDescriptor<String>(
        identity: .workroomChatMarkStyle,
        persistenceKey: "workroomChatMarkStyle",
        absence: .fallback(WorkroomChatMarkStyle.default.rawValue),
        validation: .allowedStrings(Set(WorkroomChatMarkStyle.allCases.map(\.rawValue))),
        presentations: [row(
            "workrooms", 5, "People", "Chat marks",
            ["mark", "chat icon", "seal", "monogram", "bauhaus", "symbol"]
        )]
    )

    static let sentryDiagnosticsEnabled = AppSettingDescriptor<Bool>(
        identity: .sentryDiagnosticsEnabled,
        persistenceKey: "sentryDiagnosticsEnabled",
        absence: .falseValue,
        presentations: [row(
            "advanced", 0, "Diagnostics", "Share crash & performance reports",
            ["Sentry", "crash", "hang", "performance", "profiling", "MetricKit"]
        )]
    )

    static let remoteAccessEnabled = AppSettingDescriptor<Bool>(
        identity: .remoteAccessEnabled,
        persistenceKey: "remoteAccessEnabled",
        absence: .falseValue,
        presentations: [row("remote-access", 0, nil, "Remote Access",
                            ["iPhone", "remote", "sharing"])]
    )
    /// Public hosted enrollment needs its own affirmative choice. An existing LAN opt-in must
    /// not publish a Mac over the Internet after an app update.
    static let remoteHostedEnrollmentEnabled = AppSettingDescriptor<Bool>(
        identity: .remoteHostedEnrollmentEnabled,
        persistenceKey: "remoteHostedEnrollmentEnabled",
        absence: .falseValue
    )
    /// Whether Threading keeps this Mac awake while Remote Access is on. See
    /// `RemoteAccessKeepAwake`: off by default because it changes the Mac's power use, and
    /// catalogue-only because a phone can reach this Mac only while it is already awake.
    static let remoteAccessKeepAwake = AppSettingDescriptor<String>(
        identity: .remoteAccessKeepAwake,
        persistenceKey: "remoteAccessKeepAwake",
        absence: .registered(RemoteAccessKeepAwake.off.rawValue),
        validation: .allowedStrings(Set(RemoteAccessKeepAwake.allCases.map(\.rawValue))),
        presentations: [row("remote-access", 1, "Availability", "Keep this Mac awake",
                            ["sleep", "awake", "battery", "plugged in", "power", "energy",
                             "away from home", "lid"])]
    )
    static let remoteNotificationMacActivityWindow = AppSettingDescriptor<String>(
        identity: .remoteNotificationMacActivityWindow,
        persistenceKey: "remoteNotificationMacActivityWindow",
        absence: .registered(MacNotificationActivityWindow.twoMinutes.rawValue),
        validation: .allowedStrings(Set(MacNotificationActivityWindow.allCases.map(\.rawValue))),
        presentations: [row(
            "remote-access", 5, "Notifications", "Quiet while you use this Mac",
            ["notifications", "active", "iPhone", "completion", "timeout", "Mac activity window"]
        )]
    )
    /// Developer-enabled builds may select the isolated hosted service without changing their
    /// launch environment. Public Release reads production regardless of a persisted development
    /// value, and has no presentation to disclose a control it does not contain.
#if DEBUG || THREADING_INTERNAL
    private static let remoteHostedServiceEnvironmentPresentations = [row(
        "advanced", 12, "Developer Settings", "Hosted service",
        ["development", "production", "push", "control plane", "Hosted Direct"]
    )]
#else
    private static let remoteHostedServiceEnvironmentPresentations: [AppSettingPresentation] = []
#endif
    static let remoteHostedServiceEnvironment = AppSettingDescriptor<String>(
        identity: .remoteHostedServiceEnvironment,
        persistenceKey: "remoteHostedServiceEnvironment",
        absence: .registered(RemoteHostedServiceEnvironment.production.rawValue),
        validation: .allowedStrings(Set(RemoteHostedServiceEnvironment.allCases.map(\.rawValue))),
        presentations: remoteHostedServiceEnvironmentPresentations
    )
    /// Written once the retired connection mode has been carried over to the door switches.
    ///
    /// Never seeded, and written last, so an interrupted migration re-runs. Re-running is safe
    /// and, after the first run, a no-op: the migration deletes the keys it read, so a person who
    /// later switched Tailscale off is not undone by the next launch.
    static let remoteAccessDoorMigration = AppSettingDescriptor<Bool>(
        identity: .remoteAccessDoorMigration,
        persistenceKey: "didMigrateRemoteAccessDoors",
        absence: .falseValue,
        notification: .none
    )
    /// Written the first time a public build (one that does not offer Hosted Direct) launches,
    /// after it has cleared a Remote Access switch inherited from a development build.
    ///
    /// Never seeded, because `containsValue` answers for a registered default too and a seeded
    /// marker would skip the clear on every install. Its presence is what lets a later opt-in in a
    /// public build survive the next launch.
    static let remoteAccessPublicChannelMigration = AppSettingDescriptor<Bool>(
        identity: .remoteAccessPublicChannelMigration,
        persistenceKey: "didClearRemoteAccessForPublicChannel",
        absence: .falseValue,
        notification: .none
    )
    /// The port the listener tries first.
    ///
    /// Editable because the port is now sticky: a sticky port that collides with something else
    /// on this Mac has to be movable, or the collision is permanent. The range refuses rather
    /// than clamps, so a privileged port typed into `defaults write` leaves the working value in
    /// place instead of quietly becoming 1024.
    static let remoteAccessListenerPort = AppSettingDescriptor<Int>(
        identity: .remoteAccessListenerPort,
        persistenceKey: "remoteAccessListenerPort",
        absence: .registered(Int(RemoteAccessDefaults.defaultListenerPort)),
        validation: .refusingRange(
            RemoteAccessDefaults.minimumListenerPort...RemoteAccessDefaults.maximumListenerPort
        )
    )
    /// How long a released remote viewport lease keeps holding its grid.
    ///
    /// Behavioural rather than presented: no `presentations`, so `remotePolicy` resolves to
    /// `.hidden` and this produces no Settings row and does not cross to the phone's mirror. It
    /// is reachable by `defaults write` for somebody who needs a different window, and by a test.
    ///
    /// The range clamps rather than refuses, because the nearest allowed delay is what a person
    /// typing a number meant — a port is the case where the number *is* the meaning, and a delay
    /// is not. Zero is inside the range and is the kill switch: release immediately.
    static let remoteViewportLeaseGraceSeconds = AppSettingDescriptor<Int>(
        identity: .remoteViewportLeaseGraceSeconds,
        persistenceKey: "remoteViewportLeaseGraceSeconds",
        absence: .registered(RemoteAccessDefaults.viewportLeaseGraceSeconds),
        validation: .clampingRange(
            RemoteAccessDefaults.minimumViewportLeaseGraceSeconds ...
                RemoteAccessDefaults.maximumViewportLeaseGraceSeconds
        )
    )
    /// Which routable doors get a listener.
    ///
    /// `lan` by default now that the listener presents a pinned TLS identity: the door is
    /// offered, and "This network" is the primary way a phone reaches this Mac rather than a
    /// fallback. Loopback is never in here — it is bound whenever Remote Access is on and is
    /// not a door the user sees.
    ///
    /// **The encoding is deliberately `propertyList` rather than `removeEmpty`.** An empty set
    /// is a decision ("no network may reach this Mac"), and removing the key would hand the read
    /// back to the registered default, so switching the only door off would silently switch it
    /// on again at the next launch.
    static let remoteAccessDoors = AppSettingDescriptor<[String]>(
        identity: .remoteAccessDoors,
        persistenceKey: "remoteAccessDoors",
        absence: .registered([RemoteAccessDoor.lan.rawValue]),
        presentations: [row("remote-access", 2, "Ways In", "This network",
                            ["Wi-Fi", "LAN", "local network", "VPN", "Teleport"])]
    )
    /// Whether this Mac is reachable on its tailnet.
    ///
    /// One door, one switch. Off by default, and turning it on does not put Threading on any
    /// other network: every door is bound separately, which is the guarantee
    /// `docs/REMOTE_ACCESS.md` makes about publishing "only inside the owner's tailnet".
    static let remoteAccessTailscaleEnabled = AppSettingDescriptor<Bool>(
        identity: .remoteAccessTailscaleEnabled,
        persistenceKey: "remoteAccessTailscaleEnabled",
        absence: .registered(false),
        presentations: [row("remote-access", 3, "Ways In", "Tailscale",
                            ["tailnet", "Tailscale", "VPN", "away from home"])]
    )
    /// The browser convenience on the tailnet, and nothing else.
    ///
    /// Off by default and not a way in: the phone reaches this Mac at the tailnet address the
    /// listener binds, with the certificate it pinned, so nothing here is a route. What Serve
    /// adds is a publicly trusted certificate for the `*.ts.net` name, which is the only way a
    /// *browser* on the tailnet opens Threading without a full-page certificate warning. What it
    /// costs is a public certificate-transparency entry naming this Mac and the tailnet, which is
    /// why it is a switch a person makes rather than something the tailnet door turns on.
    /// Whether a local client (keyvault) may ask the paired iPhone to approve one use of a secret
    /// with Face ID. Off by default, and never remotely mutable: the phone that approves must not
    /// be able to switch its own approval on.
    static let secretApprovalsEnabled = AppSettingDescriptor<Bool>(
        identity: .secretApprovalsEnabled,
        persistenceKey: "secretApprovalsEnabled",
        absence: .registered(false),
        presentations: [row("remote-access", 8, "Face ID Approvals", "Approve with Face ID on iPhone",
                            ["keyvault", "Face ID", "approval", "secret", "Touch ID", "iPhone"])],
        remotePolicy: .catalogueOnly
    )

    static let remoteAccessTailscaleServeEnabled = AppSettingDescriptor<Bool>(
        identity: .remoteAccessTailscaleServeEnabled,
        persistenceKey: "remoteAccessTailscaleServeEnabled",
        absence: .registered(false),
        presentations: [row("remote-access", 4, "Ways In", "Open in a browser on your tailnet",
                            ["browser", "Serve", "certificate", "tailnet", "HTTPS"])]
    )
    /// An address to advertise beside the ones enumerated from the interfaces.
    ///
    /// Empty means "advertise what this Mac actually has". It exists for the two cases
    /// enumeration cannot see: a static DNS name pointing at this Mac, and a fixed address on
    /// the far side of a VPN whose interface the Mac does not hold.
    static let remoteAccessAdvertisedHostname = AppSettingDescriptor<String>(
        identity: .remoteAccessAdvertisedHostname,
        persistenceKey: "remoteAccessAdvertisedHostname",
        absence: .emptyString,
        validation: .maximumBytes(RemoteAccessDefaults.maximumAdvertisedHostnameBytes),
        encoding: .removeEmpty
    )
    /// Whether the LAN door is announced on the network with Bonjour.
    ///
    /// On, because finding the Mac by itself is the point of the same-Wi-Fi door: without it a
    /// DHCP lease change costs a re-pair, and with it the phone re-resolves and carries on. It is
    /// still a switch, because an advertisement is a broadcast that everyone on the network can
    /// see. What it carries is this Mac's id, the protocol version and the certificate
    /// fingerprint, and never the computer name, the user's name or a project name.
    ///
    /// Turning it off leaves the door open and the addresses advertised through `/api/me`; it
    /// only stops the announcement, which is the same position a VPN or tailnet address is
    /// already in, since multicast does not cross a tunnel.
    static let remoteAccessDiscoveryEnabled = AppSettingDescriptor<Bool>(
        identity: .remoteAccessDiscoveryEnabled,
        persistenceKey: "remoteAccessDiscoveryEnabled",
        absence: .registered(true)
    )
    static let phoneReportWorkspace = AppSettingDescriptor<String>(
        identity: .phoneReportWorkspace,
        persistenceKey: "phoneReportWorkspace",
        absence: .registered(PhoneReportWorkspacePolicy.sameCheckout.rawValue),
        validation: .allowedStrings(Set(PhoneReportWorkspacePolicy.allCases.map(\.rawValue))),
        presentations: [row("remote-access", 7, "Sharing", "Reports from your phone",
                            ["shake", "report", "worktree", "workspace", "isolated"])]
    )
    static let remoteInputControlDefault = AppSettingDescriptor<String>(
        identity: .remoteInputControlDefault,
        persistenceKey: "remoteInputControlDefault",
        absence: .registered(RemoteInputControlDefault.collaborative.rawValue),
        validation: .allowedStrings(Set(RemoteInputControlDefault.allCases.map(\.rawValue))),
        presentations: [row("remote-access", 6, "Sharing", "New shared chats",
                            ["security", "collaborative", "focused", "share"])],
        remotePolicy: .ownerMutable
    )

    /// Which builds this person is willing to receive. See `UpdateChannelSubscription`.
    ///
    /// Deliberately has no fixed default. A beta build must default to the beta subscription or a
    /// friend handed a beta zip is filtered away from every beta item and never updates again —
    /// the common way onto a beta, not an exotic one. The resolved default therefore depends on
    /// `AppInfo.buildChannel`, which the accessor applies; the stored value only ever records a
    /// choice somebody actually made.
    static let updateChannelSubscription = AppSettingDescriptor<String>(
        identity: .updateChannelSubscription,
        persistenceKey: "updateChannelSubscription",
        absence: .emptyString,
        validation: .allowedStrings(
            Set(UpdateChannelSubscription.allCases.map(\.rawValue)).union([""])
        ),
        presentations: [row("general", 6, "Software Updates", "Updates you receive",
                            ["beta", "channel", "prerelease", "nightly", "updates"])]
    )
    static let automaticUpdateChecksEnabled = AppSettingDescriptor<Bool>(
        identity: .automaticUpdateChecksEnabled,
        persistenceKey: "automaticUpdateChecksEnabled",
        absence: .registered(true),
        presentations: [row("general", 7, "Software Updates",
                            "Check for updates automatically", [
                                "updates", "Sparkle", "agent", "CLI", "Claude", "Codex",
                                "Grok", "OpenCode", "Cursor"
                            ])]
    )
    static let automaticAgentUpdatesEnabled = AppSettingDescriptor<Bool>(
        identity: .automaticAgentUpdatesEnabled,
        persistenceKey: "automaticAgentUpdatesEnabled",
        absence: .registered(true),
        presentations: [row("general", 8, "Software Updates", "Update supported agents automatically",
                            ["Codex", "Claude", "CLI", "update", "rollback"])]
    )
    static let preventsIdleSystemSleepWhileAgentsWork = AppSettingDescriptor<Bool>(
        identity: .preventsIdleSystemSleepWhileAgentsWork,
        persistenceKey: "preventsIdleSystemSleepWhileAgentsWork",
        absence: .registered(false),
        presentations: [row(
            "general", 10, "This Mac", "Keep this Mac awake while agents work",
            ["sleep", "awake", "lid", "battery", "energy", "active turn"]
        )]
    )
    static let workingOrbStyle = AppSettingDescriptor<String>(
        identity: .workingOrbStyle,
        persistenceKey: "workingOrbStyle",
        absence: .registered(MotionPreferencesDefaults.workingOrbStyle.rawValue),
        validation: .allowedStrings(Set(WorkingOrbStyle.allCases.map(\.rawValue))),
        presentations: [row("motion", 1, "Animations", "Working indicator",
                            ["orb", "animation", "spinner"])]
    )
    static let sharesThemeAudio = AppSettingDescriptor<Bool>(
        identity: .sharesThemeAudio,
        persistenceKey: "sharesThemeAudio",
        absence: .registered(false),
        presentations: [row("motion", 3, "Music", "Music-reactive themes",
                            ["music", "audio", "spectrum", "equalizer", "visualizer"])]
    )
    static let themeAudioSource = AppSettingDescriptor<String>(
        identity: .themeAudioSource,
        persistenceKey: "themeAudioSource",
        absence: .registered(AudioSpectrumSource.systemID),
        validation: .maximumBytes(1_024),
        presentations: [row("motion", 4, "Music", "Audio source",
                            ["music", "audio", "source", "player", "Spotify"])]
    )
    /// Whether decoration answers agent activity at all — streams, rain, pulses, comets. The
    /// music half's switch is `sharesThemeAudio`; whether anything moves is `playsThemeMotion`.
    static let themeReactsToActivity = AppSettingDescriptor<Bool>(
        identity: .themeReactsToActivity,
        persistenceKey: "themeReactsToActivity",
        absence: .registered(true),
        presentations: [row("motion", 5, "Reactions", "React to agent activity",
                            ["reaction", "activity", "agents", "working", "particles",
                             "decoration", "motion"])]
    )
    /// How strongly decoration answers agent activity and music, as a percentage of what each
    /// theme or extension authored. A user choice, so it lives beside the audio opt-in.
    static let themeReactionStrength = AppSettingDescriptor<Int>(
        identity: .themeReactionStrength,
        persistenceKey: "themeReactionStrength",
        absence: .registered(ThemeReactionDefaults.strengthPercent),
        // 0% is a decision — reactions held at rest — not "unset", so the floor is honoured.
        validation: .clampingRange(ThemeReactionDefaults.strengthPercentRange),
        presentations: [row("motion", 6, "Reactions", "Reaction strength",
                            ["reaction", "strength", "intensity", "music", "activity",
                             "agents", "scale", "equalizer", "particles"])]
    )
    static let chatNameMorphStyle = AppSettingDescriptor<String>(
        identity: .chatNameMorphStyle,
        persistenceKey: "chatNameMorphStyle",
        absence: .registered(MotionPreferencesDefaults.chatNameMorphStyle.rawValue),
        validation: .allowedStrings(Set(ChatNameMorphStyle.allCases.map(\.rawValue))),
        presentations: [row("motion", 2, "Animations", "Chat name transition",
                            ["transition", "animation", "morph"])]
    )
    static let chromeFontFamily = AppSettingDescriptor<String>(
        identity: .chromeFontFamily,
        persistenceKey: "chromeFontFamily",
        absence: .inherit,
        validation: .maximumBytes(1_024),
        encoding: .removeEmpty,
        presentations: [row("themes", 5, "Fonts", "App font", ["typeface", "font"])]
    )
    static let conversationFontFamily = AppSettingDescriptor<String>(
        identity: .conversationFontFamily,
        persistenceKey: "conversationFontFamily",
        absence: .inherit,
        validation: .maximumBytes(1_024),
        encoding: .removeEmpty,
        presentations: [row("themes", 6, "Fonts", "Conversation font",
                            ["typeface", "font", "chat"])]
    )
    static let appTextSize = AppSettingDescriptor<String>(
        identity: .appTextSize,
        persistenceKey: "appTextSize",
        absence: .registered(AppTextSize.standard.rawValue),
        validation: .allowedStrings(Set(AppTextSize.allCases.map(\.rawValue))),
        presentations: [row("themes", 4, "Fonts", "Text size",
                            ["large text", "text size"])]
    )

    // MARK: Erased Projections

    /// This registry repeats only typed declaration names. It contains no authored setting
    /// metadata and is therefore incapable of disagreeing with a descriptor's contract.
    static let persistedDescriptors: [AnyAppSettingDescriptor] = [
        .init(defaultAgentKind), .init(githubAppClientID), .init(restoresLastSession),
        .init(restoresRunningSessions), .init(sessionRestorePolicy),
        .init(sessionRestoreWindowDays), .init(sessionRestoreLimit),
        .init(keepsPinnedSessionsAwake),
        .init(newChatOpeningPrefix), .init(newChatOpeningSuffix),
        .init(legacyClosingConfirmation),
        .init(suppressedConfirmations), .init(hiddenNotices),
        .init(closingConfirmationMigration), .init(usesAgentTitleInSidebar),
        .init(groupsSessionsByBranch), .init(groupsLoneBranches), .init(compactsSidebarTree),
        .init(followsCheckoutBranch), .init(sidebarSessionOrder),
        .init(sidebarSessionOrderIsReversed), .init(previewsSidebarChats),
        .init(nativeSidebarGroupByFact),
        .init(nativeSidebarSortByFact), .init(promptReturnKey),
        .init(discoversProjectIcons), .init(discoversAccountAvatars),
        .init(harmonizesTerminalBackgrounds), .init(agentsUseTerminalPalette),
        .init(playsThemeMotion), .init(playsThemeSounds),
        .init(convertsDroppedImages),
        .init(copiesTerminalSelection), .init(notifiesOnAttention),
        .init(notifiesOnBankedReset), .init(notifiesOnUsageWindowReset),
        .init(usageResetNotificationMinimumPercent),
        .init(disabledAttentionAlerts), .init(legacyPlaysAttentionAlertSound),
        .init(attentionAlertSound), .init(terminalBellSound), .init(soundEventChoices),
        .init(showsHiddenProjects), .init(unhidesProjectsOnWriting),
        .init(autoHidesInactiveProjects), .init(projectAutoHideDays),
        .init(silencesAllSounds), .init(disabledAttachmentDetectionAgentKinds),
        .init(includesAttachmentsOutsideProject), .init(capturesPageBeforeAgentActions),
        .init(managedWorkspaceLocation),
        .init(sessionCheckoutAuthorityPolicy),
        .init(checkoutNoticesMuted),
        .init(disabledToolGroupIDs), .init(usesContainedExtensionLauncher),
        .init(usesMCPStdioBridge), .init(showsMainThreadStallHUD), .init(ptyHostEnabled),
        .init(developerRemoteHostBinaryDirectory),
        .init(prependsCommandLineToolsToPATH),
        .init(workspaceNavigatorSelection), .init(sourceControlProviderConnections),
        .init(reportsClaudeLifecycleEvents),
        .init(installsCodexHooks), .init(readsClaudeLoginFromKeychain),
        .init(suppressesClaudeStatusLine), .init(bypassesCodexHookTrust),
        .init(claudeRemoteControl), .init(claudeTerminalRenderer),
        .init(claudeStartupSpeed), .init(codexStartupSpeed),
        .init(defaultPermissionMode), .init(localDiagnosticsEnabled),
        .init(sentryDiagnosticsEnabled),
        .init(workroomsEnabled), .init(workroomTunnelProvider), .init(workroomNgrokDomain),
        .init(workroomOwnerHandle), .init(workroomOwnerMessagesEnabled), .init(workroomChatMarkStyle),
        .init(remoteAccessEnabled),
        .init(remoteHostedEnrollmentEnabled),
        .init(remoteAccessKeepAwake),
        .init(remoteHostedServiceEnvironment),
        .init(remoteAccessDoorMigration),
        .init(remoteAccessPublicChannelMigration),
        .init(remoteAccessListenerPort),
        .init(remoteViewportLeaseGraceSeconds),
        // In catalogue order: the ways in, then the browser convenience under the tailnet one.
        // `SettingsPages` projects its rows from this list, and a search result that lands on a
        // row above the one it names is how that projection goes wrong.
        .init(remoteAccessDoors), .init(remoteAccessTailscaleEnabled),
        .init(remoteAccessTailscaleServeEnabled),
        .init(remoteNotificationMacActivityWindow),
        .init(remoteAccessAdvertisedHostname),
        .init(remoteAccessDiscoveryEnabled),
        .init(remoteInputControlDefault),
        .init(phoneReportWorkspace),
        .init(secretApprovalsEnabled),
        .init(updateChannelSubscription),
        .init(automaticUpdateChecksEnabled), .init(automaticAgentUpdatesEnabled),
        .init(preventsIdleSystemSleepWhileAgentsWork),
        .init(workingOrbStyle), .init(sharesThemeAudio), .init(themeAudioSource),
        .init(themeReactsToActivity), .init(themeReactionStrength),
        .init(chatNameMorphStyle), .init(chromeFontFamily), .init(conversationFontFamily),
        .init(appTextSize), .init(showsIPhoneButtonWhenPluggedIn)
    ]

    private static let surfaceDefinitions: [AppSettingDefinition] = [
        surfaced("tools.mail.chainMessageLimit", pageID: "tools", order: 1, section: "Mail & Proxy",
                  title: "Mail chain message limit", "mail", "chain", "message", "limit", "prompt", "reset"),
        surfaced("tools.proxyClientAccess", pageID: "tools", order: 2, section: "Mail & Proxy",
                  title: "Proxy client access", "proxy", "IP", "approve", "revoke", "forget", "device"),
        surfaced("tools.network.requestHeaders", pageID: "tools", order: 3,
                  section: "Browser Network Capture", title: "Capture request headers",
                  "browser", "network", "headers", "bodies", "capture", "development"),
        surfaced("tools.network.responseHeaders", pageID: "tools", order: 4,
                  section: "Browser Network Capture", title: "Capture response headers",
                  "browser", "network", "headers", "bodies", "capture", "development"),
        surfaced("tools.network.requestBody", pageID: "tools", order: 5,
                  section: "Browser Network Capture", title: "Capture request bodies",
                  "browser", "network", "headers", "bodies", "capture", "development"),
        surfaced("tools.network.responseBody", pageID: "tools", order: 6,
                  section: "Browser Network Capture", title: "Capture response bodies",
                  "browser", "network", "headers", "bodies", "capture", "development"),
        surfaced("general.agentTools", pageID: "general", order: 9,
                  section: "Agent Tools", title: "Check for Agent Updates",
                  "install", "update", "CLI", "TUI", "Claude", "Codex", "model", "version",
                  "agent tools"),
        surfaced("keyboard.resetShortcuts", pageID: "keyboard", order: 1, section: nil,
                  title: "Reset All Shortcuts…", "reset", "defaults", "Reset Shortcuts"),
        surfaced("themes.appTheme", pageID: "themes", order: 0, section: "App",
                  title: "App theme", "appearance", "chrome", "custom", "duplicate", "edit",
                  "delete"),
        surfaced("themes.motion", pageID: "themes", order: 2, section: "App",
                  title: "Motion", "animation", "music", "reaction", "strength"),
        surfaced("themes.classicSkins", pageID: "themes", order: 1, section: "App",
                  title: "Classic skins", "Winamp", "import", "skin"),
        surfaced("profiles.font", pageID: "profiles", order: 0, section: "Text & Colour", title: "Font",
                  "terminal font", "terminal size"),
        surfaced("profiles.cursorStyle", pageID: "profiles", order: 1, section: "Text & Colour",
                  title: "Cursor style", "cursor", "block", "underline", "bar"),
        surfaced("profiles.cursorBlink", pageID: "profiles", order: 2, section: "Text & Colour",
                  title: "Blinking cursor", "cursor", "blink"),
        surfaced("profiles.scrollback", pageID: "profiles", order: 5, section: "Behaviour",
                  title: "Lines kept", "scrollback", "history"),
        surfaced("usageWindows.openBeforeStart", pageID: "usage-windows", order: 0,
                  section: "Schedule", title: "Open a window before I start", "poke", "schedule"),
        surfaced("usageWindows.start", pageID: "usage-windows", order: 1, section: "Schedule",
                  title: "I start at", "working hours", "workday"),
        surfaced("usageWindows.stop", pageID: "usage-windows", order: 2, section: "Schedule",
                  title: "I stop at", "working hours", "workday"),
        surfaced("usageWindows.days", pageID: "usage-windows", order: 3, section: "Schedule",
                  title: "Days", "weekdays", "schedule"),
        surfaced("usageWindows.scheduledSendPolicy", pageID: "usage-windows", order: 4,
                  section: "Scheduled sends", title: "If the window has not reset",
                  "reset", "scheduled"),
        // Stored in `PreferenceStore` by `CompanySettings` (a user's choice a hosted test must not
        // write), so it is surfaced for search rather than persisted here, as limit recovery is.
        surfaced("companies.groupAccounts", pageID: "companies", order: 0, section: nil,
                  title: "Group accounts by company", "company", "payer", "group accounts"),
        surfaced("usageWindows.limitRecovery", pageID: "usage-windows", order: 5,
                  section: "Limit recovery", title: "When a session hits its usage limit",
                  "rate limit", "session limit"),
        // Sign-in rather than a stored setting, so it is surfaced instead of persisted. It used
        // to borrow the connection mode's second presentation, and that descriptor is now a
        // migration record with no row of its own. Only a channel that offers Hosted Direct
        // lists it; see `definitions(on:)`.
        surfaced(hostedDirectIdentity, pageID: "remote-access", order: 9,
                  section: "Ways In", title: "Hosted Direct",
                  "direct", "introduce", "sign in", "Threading Direct"),
        surfaced("github.ghCLI", pageID: "github", order: 1,
                  section: "Command-Line Fallbacks", title: "gh CLI",
                  "gh", "token", "credentials"),
        surfaced("github.credentialHelper", pageID: "github", order: 2,
                  section: "Command-Line Fallbacks", title: "Git credential helper",
                  "credentials", "token"),
        surfaced("privacy.filesAndFolders", pageID: "privacy", order: 0,
                  section: "System Permissions", title: "Files & Folders",
                  "permissions", "TCC", "grant"),
        surfaced("privacy.notifications", pageID: "privacy", order: 1,
                  section: "System Permissions", title: "Notifications",
                  "permissions", "TCC", "grant"),
        surfaced("privacy.accessibility", pageID: "privacy", order: 2,
                  section: "System Permissions", title: "Accessibility",
                  "permissions", "TCC", "grant"),
        surfaced("privacy.screenRecording", pageID: "privacy", order: 3,
                  section: "System Permissions", title: "Screen Recording",
                  "permissions", "TCC", "grant"),
        surfaced("advanced.settingsLocation", pageID: "advanced", order: 6,
                  section: "Locations", title: "Settings",
                  "preferences file", "where", "location", "reveal"),
        surfaced("advanced.applicationSupportLocation", pageID: "advanced", order: 7,
                  section: "Locations", title: "Projects, sessions and caches",
                  "application support", "location", "reveal"),
        surfaced("advanced.welcomeTour", pageID: "advanced", order: 8,
                  section: "Start Over", title: "First-launch walkthrough",
                  "onboarding", "welcome tour"),
        surfaced("advanced.runWelcomeTour", pageID: "advanced", order: 9,
                  section: "Start Over", title: "Run at next launch", "onboarding", "flag"),
        surfaced("advanced.resetSettings", pageID: "advanced", order: 10,
                  section: "Start Over", title: "Reset settings",
                  "reset", "start over", "fresh"),
        surfaced("advanced.resetEverything", pageID: "advanced", order: 11,
                  section: "Start Over", title: "Reset everything",
                  "erase", "corrupt", "start over"),
        surfaced("advanced.turnOffBackgroundHost", pageID: "advanced", order: 3,
                  section: "Background Sessions", title: "Turn off the background host",
                  "login items", "launch agent", "daemon", "threading-ptyd"),
        surfaced("advanced.commandLineTool", pageID: "advanced", order: 4,
                  section: "Background Sessions", title: "Command line tool",
                  "install", "symlink", "PATH", "terminal", "threading-ptyd", ".local/bin")
    ]

    /// The Hosted Direct row's identity.
    static let hostedDirectIdentity = "remoteAccess.hostedDirect"

    /// Every definition a build on `channel` carries, in catalogue order.
    ///
    /// Takes the channel rather than reading it, so a test can ask what a public build lists
    /// without the host bundle being one — a hosted test bundle carries no channel and is `.dev`.
    static func definitions(on channel: BuildChannel) -> [AppSettingDefinition] {
        persistedDescriptors.map(\.definition) + surfaceDefinitions.filter { definition in
            channel.offersHostedDirect || definition.identity != hostedDirectIdentity
        }
    }

    static let all: [AppSettingDefinition] = definitions(on: AppInfo.buildChannel)

    private static let catalogue = AppSettingDefinitionCatalogue(definitions: all)
    private static let persistedByIdentity = Dictionary(
        persistedDescriptors.map { ($0.identity, $0) },
        uniquingKeysWith: { first, _ in first }
    )

    static var issues: [String] {
        var issues = catalogue.issues
        let identities = Dictionary(grouping: persistedDescriptors, by: \.identity)
        for identity in AppSettingIdentity.allCases where identities[identity]?.count != 1 {
            issues.append(
                "typed setting identity \(identity.rawValue) appears \(identities[identity]?.count ?? 0) times"
            )
        }
        return issues.sorted()
    }

    static var registeredDefaults: [String: Any] {
        catalogue.registeredDefaults
    }

    /// Applies an authenticated-owner mutation. Dynamic identity exists only at this wire-facing
    /// boundary; authorization and typed decoding are projected from the authored descriptor.
    static func applyRemoteMutation(
        identity: String,
        value: AppSettingStoredValue,
        defaults: UserDefaults
    ) -> AppSettingRemoteMutationResult {
        guard let definition = catalogue.definition(identity) else { return .unknownSetting }
        guard definition.remotePolicy == .ownerMutable,
              let typedIdentity = AppSettingIdentity(rawValue: identity),
              let descriptor = persistedByIdentity[typedIdentity] else { return .notMutable }
        return descriptor.applyRemoteMutation(value, defaults: defaults)
    }

    static func accepts(_ selection: WorkspaceNavigatorSelection) -> Bool {
        guard case .workspaceNavigatorIdentity(let maximumIdentityBytes, _) =
            workspaceNavigatorSelection.validation.erased else { return false }
        let providerIdentifier: String
        let navigatorID: String
        switch selection {
        case .native:
            return true
        case .extensionNavigator(let extensionIdentifier, let selectedNavigatorID):
            providerIdentifier = extensionIdentifier
            navigatorID = selectedNavigatorID
        case .nativePluginNavigator(let pluginIdentifier, let selectedNavigatorID):
            providerIdentifier = pluginIdentifier
            navigatorID = selectedNavigatorID
        }
        return isValidWorkspaceNavigatorIdentity(
            providerIdentifier,
            maximumBytes: maximumIdentityBytes
        ) && isValidWorkspaceNavigatorIdentity(
            navigatorID,
            maximumBytes: maximumIdentityBytes
        )
    }

    private static func isValidWorkspaceNavigatorIdentity(
        _ value: String,
        maximumBytes: Int
    ) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed == value,
              trimmed.utf8.count <= maximumBytes
        else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator:
                return false
            default:
                return true
            }
        }
    }

    private static func surfaced(
        _ identity: String,
        pageID: String,
        order: Int,
        section: String?,
        title: String,
        _ searchTerms: String...
    ) -> AppSettingDefinition {
        AppSettingDefinition(
            identity: identity,
            persistence: nil,
            presentations: [row(pageID, order, section, title, searchTerms)],
            notification: .none,
            remotePolicy: .catalogueOnly
        )
    }

    private static func row(
        _ pageID: String,
        _ catalogueOrder: Int,
        _ section: String?,
        _ title: String,
        _ searchTerms: [String]
    ) -> AppSettingPresentation {
        AppSettingPresentation(
            pageID: pageID,
            catalogueOrder: catalogueOrder,
            section: section,
            rowAnchor: title,
            searchTerms: searchTerms
        )
    }
}

/// Independently auditable projection used by production and synthetic checker tests.
struct AppSettingDefinitionCatalogue: Sendable {
    let definitions: [AppSettingDefinition]
    let issues: [String]

    private let definitionsByIdentity: [String: AppSettingDefinition]
    private let registeredDefaultValues: [AppSettingRegisteredDefault]

    var registeredDefaults: [String: Any] {
        Dictionary(
            uniqueKeysWithValues: registeredDefaultValues.map {
                ($0.key, $0.value.propertyListValue)
            }
        )
    }

    init(definitions: [AppSettingDefinition]) {
        var issues: [String] = []
        let identities = Dictionary(grouping: definitions, by: \.identity)
        for (identity, definitions) in identities where definitions.count != 1 {
            issues.append("duplicate setting identity \(identity)")
        }

        let persisted = definitions.compactMap { definition in
            definition.persistence.map { (definition, $0) }
        }
        let keys = Dictionary(grouping: persisted, by: { $0.1.key })
        for (key, definitions) in keys where definitions.count != 1 {
            issues.append("duplicate persistence key \(key)")
        }

        let anchored = definitions.flatMap { definition in
            definition.presentations.map { (definition, $0) }
        }
        let anchors = Dictionary(grouping: anchored) {
            "\($0.1.pageID)\u{0}\($0.1.rowAnchor)"
        }
        for (_, rows) in anchors where rows.count != 1 {
            let location = rows[0].1
            issues.append(
                "duplicate row anchor \(location.pageID)/\(location.rowAnchor)"
            )
        }
        let rowsByPage = Dictionary(grouping: anchored, by: { $0.1.pageID })
        for (pageID, rows) in rowsByPage {
            let orders = rows.map { $0.1.catalogueOrder }.sorted()
            if orders != Array(0..<rows.count) {
                issues.append("\(pageID) row order is duplicate or incomplete")
            }
        }

        for (definition, persistence) in persisted {
            if case .registered(let value) = persistence.absence {
                if value.valueType != persistence.valueType {
                    issues.append("\(definition.identity) has a default of the wrong value type")
                } else if !persistence.validation.accepts(value) {
                    issues.append("\(definition.identity) has an invalid registered default")
                }
            }
        }
        for definition in definitions where !definition.presentations.isEmpty {
            if definition.remotePolicy == .hidden {
                issues.append("\(definition.identity) has a row hidden from the catalogue")
            }
            for presentation in definition.presentations
                where presentation.pageID.isEmpty || presentation.rowAnchor.isEmpty {
                issues.append("\(definition.identity) has an incomplete row location")
            }
        }
        self.definitions = definitions
        self.issues = issues.sorted()
        var registeredDefaults: [AppSettingRegisteredDefault] = []
        for definition in definitions {
            guard let persistence = definition.persistence,
                  keys[persistence.key]?.count == 1,
                  case .registered(let value) = persistence.absence else { continue }
            registeredDefaults.append(.init(key: persistence.key, value: value))
        }
        self.registeredDefaultValues = registeredDefaults
        self.definitionsByIdentity = identities.compactMapValues { candidates in
            candidates.count == 1 ? candidates[0] : nil
        }
    }

    fileprivate func definition(_ identity: String) -> AppSettingDefinition? {
        definitionsByIdentity[identity]
    }
}

private struct AppSettingRegisteredDefault: Sendable {
    let key: String
    let value: AppSettingStoredValue
}
