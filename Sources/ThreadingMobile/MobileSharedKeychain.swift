import Foundation
import Security
import ThreadingRemoteKit

/// The Security calls a shared Keychain item makes. `SystemMobileKeychain` is the one conformer
/// that touches the real Keychain; a test hands in one whose groups and failures it controls.
protocol MobileKeychainAccessing: Sendable {
    func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: AnyObject?)
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], to attributes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

struct SystemMobileKeychain: MobileKeychainAccessing {
    func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: AnyObject?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }

    func update(_ query: [String: Any], to attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}

/// What reading a shared item found.
enum MobileSharedKeychainRead: Equatable, Sendable {
    case found(Data)
    /// In neither the App Group's group nor the app's own.
    case missing
    /// The Keychain answered with an error: before the first unlock, typically. It says nothing
    /// about whether the item is there, so nothing may be concluded from it or written over it.
    case unavailable(OSStatus)
}

/// One generic password the app keeps in the App Group's Keychain group, where its extensions can
/// read it, and moves there from the app's own group the first time it reads it.
///
/// Every earlier build kept its items in the app's own group, its application identifier, which
/// no extension can read. **A read** asks the shared group first. Only when the item is not there
/// does it look in the app's own group, and then it moves what it found: it copies the bytes into
/// the shared group, reads the copy back, and deletes the original only once the copy holds the
/// same bytes. A step that fails leaves the original where it was, the read still answers its
/// bytes, and the next read tries again. An error from either group is never taken for "not
/// there", which is what keeps a locked Keychain from losing a pairing or minting a device id.
///
/// **A write** goes to the shared group only, with the item's accessibility class. A copy that a
/// move could not delete is deleted by a later read once it holds the same bytes as the shared
/// one. One that differs is older than the app's last write, and it is left alone: nothing reads
/// it while the shared copy exists.
///
/// Every query names its group except the search for the original, which cannot know the
/// application identifier's team prefix. A delete without a group would match the shared copy too.
///
/// Reads and writes of one item never overlap: the paired Macs' store closes writes while it
/// reads, and the device id is read and written under one lock.
struct MobileSharedKeychainItem: Sendable {
    enum Accessibility: Sendable {
        case whenUnlockedThisDeviceOnly
        case afterFirstUnlockThisDeviceOnly

        fileprivate var attribute: CFString {
            switch self {
            case .whenUnlockedThisDeviceOnly: return kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            case .afterFirstUnlockThisDeviceOnly: return kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
        }
    }

    private static let sharedGroup = RemoteAppGroup.identifier

    let item: RemoteSharedKeychainItem
    let accessibility: Accessibility
    /// Where a failed step of the move is logged.
    let surface: MobileDiagnosticSurface
    let keychain: any MobileKeychainAccessing

    func read() -> MobileSharedKeychainRead {
        let shared = copy(from: Self.sharedGroup)
        guard shared == .missing else {
            if case let .found(data) = shared { deleteOriginal(ifItHolds: data) }
            return shared
        }
        let groups: [String]
        switch groupsHoldingCopies() {
        case let .unavailable(status): return .unavailable(status)
        case let .groups(found): groups = found
        }
        // A copy that reached the shared group since it was read is the one to use, so ask again
        // rather than answer from the app's own group.
        guard !groups.contains(Self.sharedGroup) else { return .unavailable(errSecDuplicateItem) }
        guard let group = groups.first else { return .missing }
        switch copy(from: group) {
        case let .found(original):
            move(original, from: group)
            return .found(original)
        case .missing:
            // Gone between the search and the read: ask again rather than answer "not there".
            return .unavailable(errSecItemNotFound)
        case let .unavailable(status):
            return .unavailable(status)
        }
    }

    /// Updates the shared group's copy, or adds one there. Never touches the app's own group.
    func write(_ data: Data) -> OSStatus {
        let query = match(in: Self.sharedGroup)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessibility.attribute,
        ]
        let status = keychain.update(query, to: attributes)
        guard status == errSecItemNotFound else { return status }
        return keychain.add(query.merging(attributes) { _, new in new })
    }

    // MARK: - The move

    /// Copies the original into the shared group, reads the copy back, and deletes the original
    /// only once the copy holds the same bytes.
    private func move(_ original: Data, from group: String) {
        var attributes = match(in: Self.sharedGroup)
        attributes[kSecValueData as String] = original
        attributes[kSecAttrAccessible as String] = accessibility.attribute
        let added = keychain.add(attributes)
        guard added == errSecSuccess else {
            MobileDiagnostics.logFailure(surface, domain: .keychain, code: Int(added))
            return
        }
        guard copy(from: Self.sharedGroup) == .found(original) else {
            MobileDiagnostics.logFailure(surface, code: .writeVerification)
            return
        }
        delete(from: group)
    }

    /// Finishes a move whose delete failed: the original goes once it holds the shared bytes.
    private func deleteOriginal(ifItHolds shared: Data) {
        guard case let .groups(groups) = groupsHoldingCopies(),
              let group = groups.first(where: { $0 != Self.sharedGroup }),
              copy(from: group) == .found(shared) else { return }
        delete(from: group)
    }

    private func delete(from group: String) {
        let status = keychain.delete(match(in: group))
        guard status != errSecSuccess, status != errSecItemNotFound else { return }
        MobileDiagnostics.logFailure(surface, domain: .keychain, code: Int(status))
    }

    // MARK: - Queries

    private enum Search {
        case groups([String])
        case unavailable(OSStatus)
    }

    /// Every group that holds a copy: the shared one, and the app's own, where every earlier
    /// build kept the item. A search that names no group covers every group the app is in, and
    /// returns each copy's group with it.
    private func groupsHoldingCopies() -> Search {
        var query = match(in: nil)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        let (status, result) = keychain.copyMatching(query)
        if status == errSecItemNotFound { return .groups([]) }
        guard status == errSecSuccess, let copies = result as? [[String: Any]] else {
            return .unavailable(status == errSecSuccess ? errSecDecode : status)
        }
        var groups: [String] = []
        for copy in copies {
            // A copy whose group did not come back can be neither read nor deleted by name.
            guard let group = copy[kSecAttrAccessGroup as String] as? String else {
                return .unavailable(errSecDecode)
            }
            groups.append(group)
        }
        return .groups(groups)
    }

    private func copy(from group: String) -> MobileSharedKeychainRead {
        var query = match(in: group)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, result) = keychain.copyMatching(query)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess else { return .unavailable(status) }
        guard let data = result as? Data else { return .unavailable(errSecDecode) }
        return .found(data)
    }

    private func match(in group: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: item.service,
            kSecAttrAccount as String: item.account,
        ]
        if let group { query[kSecAttrAccessGroup as String] = group }
        return query
    }
}
