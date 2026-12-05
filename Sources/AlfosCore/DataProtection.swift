import Foundation
import OSLog

private let protLog = Logger(subsystem: "be.obsidian-it.alf", category: "DataProtection")

/// Data-at-rest hardening for the on-disk cache, Apple-native posture.
///
/// We deliberately do **not** encrypt the cache at the application level (no
/// SQLCipher, no CryptoKit). For a local, single-user product the protection
/// comes from OS layers, exactly like Apple Mail:
/// - **App Sandbox** puts the cache in `~/Library/Containers/be.obsidian-it.alf/…`,
///   which macOS 14+ gates behind TCC for other apps.
/// - **Data Protection**: the `com.apple.developer.default-data-protection`
///   entitlement (`Alfos.entitlements`) makes every file Alfos writes
///   `CompleteUntilFirstUserAuthentication` by default, unreadable until the
///   user has unlocked the Mac once since boot. macOS has no public *per-file*
///   protection setter (`URLResourceValues.fileProtection` is read-only here,
///   and `FileProtectionType` is iOS-only), so the entitlement default IS the
///   mechanism, there is nothing to call at runtime.
/// - **FileVault** (a user setting) encrypts the whole volume at rest.
///
/// This helper only adds what the entitlement does not: tight POSIX permissions
/// on the data directory, and a launch-time check that we are actually sandboxed
/// (a bare `swift run` dev build gets none of the OS protection).
///
/// Known residual: a tool the user granted Full Disk Access (Terminal, an LLM
/// CLI) bypasses TCC and reads the cache in clear. Closing that needs
/// app-level encryption of the mail body cache, a planned follow-up.
public enum DataProtection {
    /// True when running inside the macOS App Sandbox container. The protection
    /// class and TCC gating only apply to the signed, sandboxed build; a bare
    /// `swift run` dev build writes to the real `~/Library/Application Support`
    /// with none of it.
    public static var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    /// Tighten the data directory to owner-only POSIX perms (`0700`). Cheap,
    /// idempotent, and best-effort: failures are logged, never thrown, so a
    /// hardening hiccup can never stop the app from opening its database.
    ///
    /// Inside the sandbox this is largely redundant with the TCC container gate,
    /// but it still matters for the unsandboxed dev build (real
    /// `~/Library/Application Support`, no TCC) where it stops other local users.
    public static func harden(directory url: URL) {
        do {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: url.path
            )
        } catch {
            protLog.error("chmod 0700 failed for \(url.path, privacy: .public): \(String(describing: error))")
        }
    }
}
