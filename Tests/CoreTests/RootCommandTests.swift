@testable import Core
import Foundation
import XCTest

/// Starts a program and returns its exit status and everything it printed.
private func execute(_ command: [String], environment: [String: String]? = nil) throws -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: command[0])
    process.arguments = Array(command.dropFirst())
    if let environment { process.environment = environment }
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

private func scratchFolder(_ test: XCTestCase) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    return folder
}

final class RootShellTests: XCTestCase {
    /// What another program can plant in the environment of this app: a startup file, a function, and a folder of fake tools.
    func testNothingFromTheEnvironmentRuns() throws {
        let folder = try scratchFolder(self)
        let marker = folder.appendingPathComponent("ran").path
        let startup = folder.appendingPathComponent("startup.sh").path
        try "echo startup >> '\(marker)'".write(toFile: startup, atomically: true, encoding: .utf8)
        let fake = folder.appendingPathComponent("sed").path
        try "#!/bin/sh\necho fake >> '\(marker)'".write(toFile: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake)
        let planted = [
            "BASH_ENV": startup, "ENV": startup, "SHELLOPTS": "xtrace", "PATH": folder.path + ":/usr/bin:/bin",
            "BASH_FUNC_cut%%": "() { echo function >> '\(marker)'; }"
        ]
        let script = "sed -n 1p /dev/null; cut -c 1 /dev/null; echo \"$PATH $1\""
        _ = try execute(["/bin/bash", "-c", script, "test", "x"], environment: planted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker), "the traps work on an ordinary bash")
        try FileManager.default.removeItem(atPath: marker)

        let result = try execute(RootShell.bash(script, ["a b"]), environment: planted)
        XCTAssertEqual(result.output, "/usr/bin:/bin:/usr/sbin:/sbin a b\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
    }

    func testTerminalCommandSurvivesTheShell() throws {
        let values = ["/Volumes/it's here/$HOME `id`.app", "", "a\"b\\c", "--flag"]
        let command = RootShell.forTerminal(["/usr/bin/printf", "[%s]"] + values)
        XCTAssertTrue(command.hasPrefix("/usr/bin/sudo /usr/bin/printf '[%s]' "))
        let pasted = String(command.dropFirst("/usr/bin/sudo ".count))
        for shell in ["/bin/zsh", "/bin/bash"] {
            XCTAssertEqual(try execute([shell, "-c", pasted]).output, values.map { "[\($0)]" }.joined())
        }
    }
}

final class SudoTouchIDCommandTests: XCTestCase {
    private var file = ""

    override func setUpWithError() throws { file = try scratchFolder(self).appendingPathComponent("sudo_local").path }

    private var contents: String? { try? String(contentsOfFile: file, encoding: .utf8) }

    /// The command as it is pasted, with `sudo` taken out, in both shells.
    func testPastedCommandTurnsItOnAndOff() throws {
        for shell in ["/bin/zsh", "/bin/bash"] {
            for enable in [true, false] {
                let command = SudoTouchID.terminalCommand(enable: enable, path: file)
                XCTAssertTrue(command.hasPrefix("/usr/bin/sudo /usr/bin/env -i "))
                let result = try execute([shell, "-c", String(command.dropFirst("/usr/bin/sudo ".count))])
                XCTAssertEqual(result.status, 0, result.output)
                XCTAssertEqual(SudoTouchID.isEnabled(contents: contents), enable)
            }
        }
    }

    /// The script travels inside the command, so there is no file that another program could swap.
    func testCommandNamesNoOtherFile() {
        for enable in [true, false] {
            let command = SudoTouchID.terminalCommand(enable: enable)
            XCTAssertTrue(command.hasSuffix(" jmacostweaker /etc/pam.d/sudo_local"))
            XCTAssertFalse(command.contains(NSTemporaryDirectory()))
            XCTAssertFalse(command.contains(".command"))
        }
    }

    /// A full disk, played by a limit on file size. The lines the user keeps in the file must survive.
    func testAFailedWriteLeavesTheFileAlone() throws {
        let before = "# mine\nauth       sufficient     pam_smartcard.so\n\(SudoTouchID.marker)\nauth       sufficient     pam_tid.so\n"
        try before.write(toFile: file, atomically: true, encoding: .utf8)
        for script in [SudoTouchID.disableScript, SudoTouchID.enableScript] {
            let full = "trap '' XFSZ; ulimit -f 0; exec /bin/bash -p -c \"$1\" test \"$2\""
            let result = try execute(["/bin/bash", "-c", full, "test", script, file])
            XCTAssertNotEqual(result.status, 0, result.output)
            XCTAssertEqual(contents, before)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: (file as NSString).deletingLastPathComponent), ["sudo_local"])
        }
    }
}

final class ReleaseReplyTests: XCTestCase {
    private struct Endless: AsyncSequence, AsyncIteratorProtocol {
        let count: Counter
        func makeAsyncIterator() -> Endless { self }
        mutating func next() async -> UInt8? { count.value += 1; return 0x20 }
    }

    private final class Counter: @unchecked Sendable { var value = 0 }

    func testAnEndlessReplyIsLeftAtTheLimit() async throws {
        let count = Counter()
        let data = try await ReleaseCheck.collect(Endless(count: count))
        XCTAssertNil(data)
        XCTAssertEqual(count.value, ReleaseCheck.maximumResponseSize + 1)
    }

    func testAShortReplyArrivesWhole() async throws {
        let reply = Data(#"{"tag_name":"v1.2.3"}"#.utf8)
        let stream = AsyncStream { continuation in
            for byte in reply { continuation.yield(byte) }
            continuation.finish()
        }
        let data = try await ReleaseCheck.collect(stream)
        XCTAssertEqual(data, reply)
    }
}
