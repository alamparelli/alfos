import Foundation
import Security

/// Keychain storage for IMAP app passwords. Secrets live HERE, never in
/// `config.json`. Used by the Gmail archive path: Gmail can't be archived
/// through Mail.app's AppleScript layer (a scripted `move`/`delete` never
/// removes the `\Inbox` label server-side), so for Gmail accounts the harness
/// archives over IMAP directly (`UID MOVE` out of INBOX into All Mail) using an
/// app password the user stores here. App password = no OAuth/CASA.
///
/// One generic-password item per account email, service-scoped to the Alfos
/// bundle. The cockpit writes it (human, from Settings); the harness reads it.
public enum Keychain {
    /// Scopes our items so they never collide with other apps' Keychain entries.
    public static let service = "be.obsidian-it.alf.imap"

    public enum KeychainError: Error, CustomStringConvertible {
        case unexpectedStatus(OSStatus)
        public var description: String {
            switch self {
            case .unexpectedStatus(let s):
                return "keychain error \(s): \(SecCopyErrorMessageString(s, nil) as String? ?? "unknown")"
            }
        }
    }

    /// Store (or replace) the app password for `account` (the email). Delete-then-add
    /// keeps it idempotent and avoids `errSecDuplicateItem`.
    public static func setPassword(_ password: String, account: String) throws {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(password.utf8)
        // Readable while the device is unlocked; not synced to iCloud Keychain.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    }

    /// Read the app password for `account`, or nil if none is stored.
    public static func password(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// True when an app password is stored for `account` (without returning the secret).
    public static func hasPassword(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// Remove the stored app password for `account` (no error if absent).
    public static func deletePassword(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
