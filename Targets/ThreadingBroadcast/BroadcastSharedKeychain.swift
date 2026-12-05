import Foundation
import Security
import ThreadingRemoteKit

/// Reads the items Threading Remote keeps in the App Group's Keychain group: the paired Macs and
/// this iPhone's device id.
///
/// Read only. The app is the items' only writer: a device id minted here would be one no Mac
/// knows, and a pairing rewritten here could lose the app's newer one. Every query names the App
/// Group's access group, which on iOS is also a Keychain group every member of the App Group reads.
enum BroadcastSharedKeychain {
    enum Read: Equatable {
        case found(Data)
        case missing
        /// The Keychain answered with an error. It says nothing about whether the item is there.
        case unavailable(OSStatus)
    }

    static func read(_ item: RemoteSharedKeychainItem) -> Read {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: item.service,
            kSecAttrAccount as String: item.account,
            kSecAttrAccessGroup as String: RemoteAppGroup.identifier,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess, let data = result as? Data else {
            return .unavailable(status == errSecSuccess ? errSecDecode : status)
        }
        return .found(data)
    }
}
