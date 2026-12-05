import Foundation

// Private libsystem API (spawn_private.h): make the spawned child DISCLAIM the
// parent's TCC responsibility, so it becomes its own responsible process. Without
// it, a child spawned by the cockpit (a GUI app) inherits the cockpit's identity,
// and any Apple Events / EventKit prompt + grant is keyed to `Alfos.app` instead of
// the `alfos` helper, which is NOT the identity the launchd autonomous path uses,
// so the grant wouldn't be reused. Stable since 10.14; safe under Developer ID
// (non-MAS) distribution.
@_silgen_name("responsibility_spawnattrs_setdisclaim")
private func responsibility_spawnattrs_setdisclaim(_ attrs: posix_spawnattr_t?, _ disclaim: Int32) -> Int32

/// Run a helper binary as its OWN TCC-responsible process and capture stdout.
///
/// The cockpit uses this to drive the embedded `alfos` helper
/// (`alfosBinaryForLaunchd`) so permission prompts/grants key to `alfos`
/// (be.obsidian-it.alf.cli), the exact identity launchd uses for automations.
/// A permission granted during setup is then the one the autonomous path reuses,
/// and it survives app updates.
public enum DisclaimedRun {
    public struct Output: Sendable {
        public let code: Int32
        public let stdout: String
    }

    /// Blocking. Inherits the caller's environment so EventKit/Apple Events prompts
    /// surface in the user's GUI session. stderr is left inherited (kept out of the
    /// captured stdout so `--json` stays parseable).
    public static func run(_ executable: String, _ arguments: [String]) -> Output {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { return Output(code: -1, stdout: "pipe() failed") }
        let readFD = fds[0], writeFD = fds[1]

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDOUT_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, readFD)
        posix_spawn_file_actions_addclose(&fileActions, writeFD)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        _ = responsibility_spawnattrs_setdisclaim(attr, 1)

        let args = [executable] + arguments
        var argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        argv.append(nil)
        var envp: [UnsafeMutablePointer<CChar>?] = ProcessInfo.processInfo.environment
            .map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)

        defer {
            for p in argv where p != nil { free(p) }
            for p in envp where p != nil { free(p) }
            posix_spawn_file_actions_destroy(&fileActions)
            posix_spawnattr_destroy(&attr)
        }

        var pid: pid_t = 0
        let spawnErr = posix_spawn(&pid, executable, &fileActions, &attr, argv, envp)
        close(writeFD)   // parent: drop the write end so the read sees EOF on child exit
        guard spawnErr == 0 else {
            close(readFD)
            return Output(code: -1, stdout: "posix_spawn failed (errno \(spawnErr))")
        }

        let handle = FileHandle(fileDescriptor: readFD, closeOnDealloc: true)
        let data = handle.readDataToEndOfFile()
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        let exitCode: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : -1
        return Output(code: exitCode, stdout: String(data: data, encoding: .utf8) ?? "")
    }
}
