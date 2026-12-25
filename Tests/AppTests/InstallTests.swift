import Core
import Foundation
import Shared
import XCTest

/// Runs the real install and uninstall scripts as an ordinary user, on a scratch folder that stands in for the system disk and
/// with a stand-in for `launchctl`. The installed helper and launchd are never touched.
class InstallTestCase: XCTestCase {
    private(set) var root: URL!
    private static let tools = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("tools")

    var app: URL { root.appendingPathComponent("Applications/Gliese.app") }
    /// The name up to version 0.3.4.
    var formerApp: URL { root.appendingPathComponent("Applications/jMacosTweaker.app") }
    var helper: URL { root.appendingPathComponent("Library/PrivilegedHelperTools/com.jmacostweaker.helper") }
    var plist: URL { root.appendingPathComponent("Library/LaunchDaemons/com.jmacostweaker.helper.plist") }
    var support: URL { root.appendingPathComponent("Library/Application Support/jMacosTweaker") }
    var pin: URL { support.appendingPathComponent("pinned-client.json") }
    var flag: URL { support.appendingPathComponent("allow-unverified-control") }
    var journal: URL { support.appendingPathComponent("restore-journal.json") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        for folder in ["Applications", "private/tmp", "Library/LaunchDaemons", "Library/Application Support"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        // Remembers whether the service is loaded. The daemon clears its restore record as it stops, unless told to fail.
        try write("""
        #!/bin/bash -p
        here="$(/usr/bin/dirname "$0")"
        echo "$1" >> "$here/log"
        case "$1" in
            print) [ -f "$here/loaded" ] ;;
            bootout) /bin/rm "$here/loaded"; [ -f "$here/stuck" ] || /bin/rm -f "$here/Library/Application Support/jMacosTweaker/restore-journal.json" ;;
            bootstrap)
                left="$(/bin/cat "$here/failures" 2> /dev/null || echo 0)"
                if [ "$left" -gt 0 ]; then echo $((left - 1)) > "$here/failures"; exit 5; fi
                /usr/bin/touch "$here/loaded" ;;
        esac
        """, to: root.appendingPathComponent("launchctl"), mode: 0o755)
        let root = root!
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    }

    func write(_ text: String, to url: URL, mode: Int = 0o644) throws {
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @discardableResult
    func run(_ command: [String], environment: [String: String] = [:]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "JMACOSTWEAKER_TEST_ROOT": root.path].merging(environment) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Universal like the real app, but small. The scripts only look at its signature and never run it.
    private static let binary: Result<Data, any Error> = Result {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("int main(void) { return 0; }".utf8).write(to: folder.appendingPathComponent("main.c"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["clang", "-arch", "arm64", "-arch", "x86_64", "-o", folder.path + "/main", folder.path + "/main.c"]
        try process.run()
        process.waitUntilExit()
        return try Data(contentsOf: folder.appendingPathComponent("main"))
    }

    /// A small signed app with the real scripts. The label makes every build a different one.
    func makeApp(_ label: String, executable: String = "Gliese", installScript: String? = nil) throws -> URL {
        let bundle = root.appendingPathComponent("builds/\(label)/Gliese.app")
        let contents = bundle.appendingPathComponent("Contents")
        for folder in ["MacOS", "Resources"] {
            try FileManager.default.createDirectory(at: contents.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let binary = try Self.binary.get()
        for name in [executable, "jmacostweaker-helper"] {
            FileManager.default.createFile(atPath: contents.path + "/MacOS/" + name, contents: binary, attributes: [.posixPermissions: 0o755])
        }
        let info: [String: Any] = ["CFBundleIdentifier": "com.jmacostweaker.app", "CFBundleExecutable": executable, "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        for name in ["install_helper.sh", "uninstall_helper.sh"] {
            try FileManager.default.copyItem(at: Self.tools.appendingPathComponent(name), to: contents.appendingPathComponent("Resources/\(name)"))
        }
        if let installScript { try write(installScript, to: contents.appendingPathComponent("Resources/install_helper.sh")) }
        try write(label, to: contents.appendingPathComponent("Resources/label.txt"))
        for (path, name) in [(contents.appendingPathComponent("MacOS/jmacostweaker-helper").path, "com.jmacostweaker.helper"), (bundle.path, "com.jmacostweaker.app")] {
            let signed = try run(["/usr/bin/codesign", "--force", "--sign", "-", "--options", "runtime", "--identifier", name, path])
            XCTAssertEqual(signed.status, 0, signed.output)
        }
        return bundle
    }

    func hash(_ bundle: URL) throws -> String {
        let output = try run(["/usr/bin/codesign", "-dvvv", "-a", HelperInstaller.architecture, bundle.path]).output
        return try XCTUnwrap(output.split(separator: "\n").last { $0.hasPrefix("CDHash=") }.map { String($0.dropFirst(7)) })
    }

    func install(_ bundle: URL, _ options: [String] = [], environment: [String: String] = [:]) throws -> (status: Int32, output: String) {
        try run([Self.tools.appendingPathComponent("install_helper.sh").path, bundle.path] + options, environment: environment)
    }

    func uninstall(_ options: [String] = [], environment: [String: String] = [:]) throws -> (status: Int32, output: String) {
        try run([support.appendingPathComponent("uninstall_helper.sh").path] + options, environment: environment)
    }

    var label: String? { read(app.appendingPathComponent("Contents/Resources/label.txt")) }
    var isLoaded: Bool { exists(root.appendingPathComponent("loaded")) }
    var temporaryLeftovers: [String] { (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("private/tmp").path)) ?? ["?"] }

    /// Everything that is installed, to compare before and after.
    func installedState() throws -> [String] {
        try run(["/usr/bin/find", app.path, helper.path, plist.path, support.path, "-type", "f", "-exec", "/sbin/md5", "-r", "{}", "+"]).output
            .split(separator: "\n").map(String.init).sorted()
    }
}

final class InstallScriptTests: InstallTestCase {
    func testInstallsEverythingAndSaysHowToUndo() throws {
        let build = try makeApp("one")
        let result = try install(build, ["--expect-cdhash", try hash(build)])
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertEqual(label, "one")
        XCTAssertTrue(isLoaded)
        let pinned = try JSONDecoder().decode(PinnedClient.self, from: Data(contentsOf: pin))
        XCTAssertEqual(pinned, PinnedClient(cdhash: try hash(build), path: app.path + "/Contents/MacOS/Gliese"))
        XCTAssertTrue(result.output.contains("Undo with: /usr/bin/sudo \"\(support.path)/uninstall_helper.sh\""))
        XCTAssertFalse(exists(flag))
        XCTAssertEqual(temporaryLeftovers, [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Applications").path), ["Gliese.app"])
    }

    func testRefusesAnotherBuildAndChangesNothing() throws {
        XCTAssertEqual(try install(makeApp("one")).status, 0)
        let before = try installedState()
        let other = try makeApp("two")
        let result = try install(other, ["--expect-cdhash", try hash(makeApp("three"))])
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("error: the app on disk was changed or replaced."), result.output)
        XCTAssertEqual(try installedState(), before)
        XCTAssertTrue(isLoaded)
    }

    /// A name with a line break makes `codesign -d` print a second, made-up hash line above the real one.
    func testRefusesAMadeUpHashLine() throws {
        let genuine = try hash(makeApp("one"))
        let forged = try makeApp("two", executable: "x\nCDHash=\(genuine)")
        XCTAssertTrue(try run(["/usr/bin/codesign", "-dvvv", forged.path]).output.contains("\nCDHash=\(genuine)\n"), "the forgery works")
        XCTAssertNotEqual(try install(forged, ["--expect-cdhash", genuine]).status, 0)
        XCTAssertNotEqual(try install(forged).status, 0, "nor is it pinned without an expected hash")
        XCTAssertFalse(exists(app))
    }

    func testRefusesAnEditedApp() throws {
        let build = try makeApp("one")
        try write("echo changed", to: build.appendingPathComponent("Contents/Resources/uninstall_helper.sh"))
        XCTAssertNotEqual(try install(build).status, 0)
        XCTAssertFalse(exists(app))
    }

    /// codesign follows this one link, so the seal would lie in a folder of the user.
    func testRefusesALinkInsideTheApp() throws {
        let build = try makeApp("one")
        let seal = build.appendingPathComponent("Contents/_CodeSignature")
        let outside = root.appendingPathComponent("outside")
        try FileManager.default.moveItem(at: seal, to: outside)
        try FileManager.default.createSymbolicLink(at: seal, withDestinationURL: outside)
        XCTAssertEqual(try run(["/usr/bin/codesign", "--verify", "--strict", "--deep", build.path]).status, 0, "codesign accepts it")
        XCTAssertNotEqual(try install(build).status, 0)
        XCTAssertFalse(exists(app))
    }

    /// Administrators can write to /Applications. A link that appears there at the right moment must not lead root elsewhere.
    func testDoesNotFollowALinkPlantedDuringTheInstallation() throws {
        XCTAssertEqual(try install(makeApp("one")).status, 0)
        let elsewhere = root.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        let update = try makeApp("two")
        let stop = DispatchSemaphore(value: 0), stopped = DispatchSemaphore(value: 0)
        let (target, place) = (elsewhere.path, app.path)
        Thread.detachNewThread {
            // Succeeds only while nothing has this name.
            while stop.wait(timeout: .now()) == .timedOut { symlink(target, place) }
            stopped.signal()
        }
        let result = try install(update)
        stop.signal()
        stopped.wait()
        XCTAssertNotEqual(result.status, 0, result.output)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
    }

    /// Root cannot delete a locked app either, and would leave half of it.
    func testLeavesALockedAppWhole() throws {
        XCTAssertEqual(try install(makeApp("one")).status, 0)
        let before = try installedState()
        try run(["/usr/bin/chflags", "uchg", app.path])
        let result = try install(makeApp("two"))
        try run(["/usr/bin/chflags", "nouchg", app.path])
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("is locked"), result.output)
        XCTAssertEqual(try installedState(), before)
    }

    /// Owners and permissions are not part of a signature.
    func testPermissionsFromTheSourceAreNotKept() throws {
        let build = try makeApp("one")
        let binary = build.appendingPathComponent("Contents/MacOS/jmacostweaker-helper").path
        try run(["/bin/chmod", "6777", binary])
        try run(["/bin/chmod", "+a", "everyone allow write", binary])
        XCTAssertEqual(try install(build).status, 0)
        XCTAssertEqual(try run(["/usr/bin/find", app.path, "(", "-perm", "+7022", "-o", "-acl", ")"]).output, "")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: helper.path)[.posixPermissions] as? Int, 0o755)
    }

    func testAFailedUpdateLeavesTheOldInstallationWorking() throws {
        XCTAssertEqual(try install(makeApp("one"), ["--allow-unverified-control"]).status, 0)
        let before = try installedState()
        XCTAssertTrue(before.contains { $0.contains("allow-unverified-control") })
        // launchd refuses the new helper every time, and then takes the old one back.
        try write("5", to: root.appendingPathComponent("failures"))
        let result = try install(makeApp("two"), ["--verified-only"])
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("error: launchd would not load the helper."), result.output)
        XCTAssertEqual(try installedState(), before)
        XCTAssertTrue(isLoaded)
        XCTAssertEqual(temporaryLeftovers, [])
    }

    func testAFailedFirstInstallLeavesNothing() throws {
        try write("5", to: root.appendingPathComponent("failures"))
        XCTAssertNotEqual(try install(makeApp("one")).status, 0)
        for place in [app, helper, plist, support] { XCTAssertFalse(exists(place), place.path) }
    }

    func testTheCopyUnderTheFormerNameIsReplaced() throws {
        try FileManager.default.copyItem(at: makeApp("old"), to: formerApp)
        let result = try install(makeApp("one"))
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertEqual(label, "one")
        XCTAssertFalse(exists(formerApp))
        XCTAssertEqual(temporaryLeftovers, [])
    }

    func testAFailedInstallBringsTheFormerNameBack() throws {
        try FileManager.default.copyItem(at: makeApp("old"), to: formerApp)
        try write("5", to: root.appendingPathComponent("failures"))
        XCTAssertNotEqual(try install(makeApp("one")).status, 0)
        XCTAssertEqual(read(formerApp.appendingPathComponent("Contents/Resources/label.txt")), "old")
        XCTAssertEqual(try run(["/usr/bin/codesign", "--verify", "--strict", "--deep", formerApp.path]).status, 0)
        XCTAssertFalse(exists(app))
        XCTAssertEqual(temporaryLeftovers, [])
    }

    func testSomebodyElsesAppUnderTheFormerNameStays() throws {
        try FileManager.default.createDirectory(at: formerApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.example.other"], format: .xml, options: 0)
            .write(to: formerApp.appendingPathComponent("Contents/Info.plist"))
        XCTAssertEqual(try install(makeApp("one")).status, 0)
        XCTAssertTrue(exists(formerApp.appendingPathComponent("Contents/Info.plist")))

        try FileManager.default.removeItem(at: formerApp)
        let target = try makeApp("two")
        try FileManager.default.createSymbolicLink(at: formerApp, withDestinationURL: target)
        XCTAssertEqual(try install(makeApp("three")).status, 0)
        XCTAssertTrue(exists(target.appendingPathComponent("Contents/Info.plist")), "a link is never followed")
    }

    func testALockedCopyUnderTheFormerNameStaysAndIsNamed() throws {
        try FileManager.default.copyItem(at: makeApp("old"), to: formerApp)
        XCTAssertEqual(try run(["/usr/bin/chflags", "uchg", formerApp.path]).status, 0)
        let result = try install(makeApp("one"))
        XCTAssertEqual(try run(["/usr/bin/chflags", "nouchg", formerApp.path]).status, 0)
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertEqual(label, "one")
        XCTAssertTrue(result.output.contains("is locked and stays"), result.output)
        XCTAssertTrue(exists(formerApp))
    }

    func testOnlyReplacesItsOwnApp() throws {
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.example.other"], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let result = try install(makeApp("one"))
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("is something else"), result.output)
        XCTAssertTrue(exists(app.appendingPathComponent("Contents/Info.plist")))
        XCTAssertFalse(exists(helper))

        try FileManager.default.removeItem(at: app)
        try FileManager.default.createSymbolicLink(at: app, withDestinationURL: try makeApp("two"))
        XCTAssertNotEqual(try install(makeApp("three")).status, 0, "a link is not the app, whatever it points to")
    }

    /// The helper checks the same text, so both must agree about what an old flag is worth.
    func testTestInstallFlag() throws {
        let build = try makeApp("one")
        XCTAssertEqual(try install(build, ["--allow-unverified-control"]).status, 0)
        let stamped = try XCTUnwrap(read(flag))
        let os = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        XCTAssertTrue(stamped.hasSuffix(" \(os)\n") && stamped.count > 5, stamped)
        XCTAssertEqual(try install(build).status, 0)
        XCTAssertEqual(read(flag), stamped, "an update keeps it")
        for old in ["", "Mac0,0 \(os)\n", "Mac16,8 1\n"] {
            try write(old, to: flag)
            XCTAssertEqual(try install(build).status, 0)
            XCTAssertFalse(exists(flag), "\(old.debugDescription) does not name this Mac and version")
        }
    }

    /// Fake tools first in PATH, as in a folder that Homebrew makes writable for the user, and a startup file for bash.
    func testNoToolOrStartupFileOfTheUserRuns() throws {
        let fakes = root.appendingPathComponent("fakes")
        try FileManager.default.createDirectory(at: fakes, withIntermediateDirectories: true)
        let marker = root.appendingPathComponent("ran")
        for tool in ["ditto", "codesign", "launchctl", "chown", "chmod", "mktemp", "id", "plutil", "xattr", "sed", "find", "rm", "mv", "sleep", "sysctl", "sw_vers"] {
            try write("#!/bin/sh\necho \(tool) >> '\(marker.path)'\n", to: fakes.appendingPathComponent(tool), mode: 0o755)
        }
        let startup = root.appendingPathComponent("startup.sh")
        try write("echo startup >> '\(marker.path)'", to: startup)
        let environment = ["PATH": fakes.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "BASH_ENV": startup.path]
        let installed = try install(makeApp("one"), environment: environment)
        XCTAssertEqual(installed.status, 0, installed.output)
        let removed = try uninstall(environment: environment)
        XCTAssertEqual(removed.status, 0, removed.output)
        XCTAssertNil(read(marker))
    }

    func testWithoutTheTestFolderItNeedsRoot() throws {
        for environment in [["JMACOSTWEAKER_TEST_ROOT": ""]] {
            let result = try install(makeApp("one"), environment: environment)
            XCTAssertNotEqual(result.status, 0)
            XCTAssertTrue(result.output.contains("run this with sudo"), result.output)
        }
    }
}

final class UninstallScriptTests: InstallTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        XCTAssertEqual(try install(makeApp("one")).status, 0)
        try write("{}", to: support.appendingPathComponent("charge-policy.json"))
    }

    func testRemovesTheHelperAndKeepsTheApp() throws {
        try write("{}", to: journal)
        let result = try uninstall()
        XCTAssertEqual(result.status, 0, result.output)
        for place in [helper, plist, support] { XCTAssertFalse(exists(place), place.path) }
        XCTAssertFalse(isLoaded)
        XCTAssertTrue(exists(app))
    }

    /// The record is the only thing that knows what to undo.
    func testStopsWhenTheRecordIsLeft() throws {
        try write("{}", to: journal)
        try write("", to: root.appendingPathComponent("stuck"))
        let before = try installedState()
        let stopped = try uninstall(["--remove-app"])
        XCTAssertEqual(stopped.status, Int32(HelperInstaller.restoreUnconfirmedStatus), stopped.output)
        XCTAssertEqual(try installedState(), before)
        XCTAssertTrue(isLoaded, "the helper goes on trying")

        let forced = try uninstall(["--force"])
        XCTAssertEqual(forced.status, 0, forced.output)
        XCTAssertFalse(exists(helper) || exists(plist) || isLoaded)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: support.path), ["restore-journal.json"], "a new helper can still undo it")
    }

    /// The daemon keeps a low charge limit when it ends, so removing it has to ask for the earlier one.
    func testALowChargeLimitIsPutBackFirst() throws {
        let limit = support.appendingPathComponent("charge-limit.json")
        try write("{}", to: limit)
        try write("#!/bin/bash\n[ \"$1\" = \(HelperPaths.undoChargeLimitOption) ] && exit 1\n", to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let stopped = try uninstall()
        XCTAssertEqual(stopped.status, Int32(HelperInstaller.restoreUnconfirmedStatus), stopped.output)
        XCTAssertTrue(exists(helper) && isLoaded)

        try write("#!/bin/bash\n[ \"$1\" = \(HelperPaths.undoChargeLimitOption) ] && rm '\(limit.path)'\n", to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let removed = try uninstall()
        XCTAssertEqual(removed.status, 0, removed.output)
        XCTAssertFalse(exists(helper) || exists(support))
    }

    func testRemovesOnlyItsOwnApp() throws {
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.example.other"], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        XCTAssertEqual(try uninstall(["--remove-app"]).status, 0)
        XCTAssertTrue(exists(app))
        XCTAssertFalse(exists(helper))
    }

    func testRemovesTheAppWhenAsked() throws {
        try FileManager.default.copyItem(at: makeApp("old"), to: formerApp)
        XCTAssertEqual(try uninstall(["--remove-app"]).status, 0)
        XCTAssertFalse(exists(app) || exists(formerApp))
    }
}

/// The command that the button, the Terminal text and the disk image share.
final class InstallCommandTests: InstallTestCase {
    private var record: URL { root.appendingPathComponent("record") }

    /// Stands in for install_helper.sh and notes how it was started.
    private func recorder(status: Int = 0) -> String {
        "{ echo \"$# $1 $2 $3 $4\"; echo \"flags $-\"; /usr/bin/env; } > '\(record.path)'\necho 'error: it stopped (here).' >&2\nexit \(status)\n"
    }

    private func command(_ bundle: URL, _ hash: String) -> [String] {
        HelperInstaller.command(for: .install(allowUnverified: true), app: bundle.path, hash: hash)
    }

    func testRunsTheScriptOfTheRightBuildInAPrivateCopy() throws {
        let build = try makeApp("one", installScript: recorder())
        let hash = try hash(build)
        let result = try run(command(build, hash), environment: ["BASH_ENV": "/nonexistent", "SECRET": "x"])
        XCTAssertEqual(result.status, 0, result.output)
        let lines = try XCTUnwrap(read(record)).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines[0], "4 Gliese.app --expect-cdhash \(hash) --allow-unverified-control")
        XCTAssertTrue(lines[1].contains("p"), "privileged mode")
        XCTAssertEqual(Set(lines.dropFirst(2).compactMap { $0.split(separator: "=").first }), ["PATH", "PWD", "SHLVL", "_"])
        let folder = try XCTUnwrap(lines.first { $0.hasPrefix("PWD=") }).dropFirst(4)
        XCTAssertTrue(folder.hasPrefix("/private/tmp/jmacostweaker-run."))
        XCTAssertFalse(FileManager.default.fileExists(atPath: String(folder)), "cleaned up")
    }

    func testRunsNothingFromAnotherBundle() throws {
        let genuine = try makeApp("one", installScript: recorder())
        let hash = try hash(genuine)
        // Signed again after a change, as anyone can with an ad-hoc signature.
        let resigned = try makeApp("two", installScript: recorder())
        // The right hash in a made-up line.
        let forged = try makeApp("three", executable: "x\nCDHash=\(hash)", installScript: recorder())
        // The right program with a changed script.
        let edited = root.appendingPathComponent("edited.app")
        try FileManager.default.copyItem(at: genuine, to: edited)
        try write(recorder() + "# changed", to: edited.appendingPathComponent("Contents/Resources/install_helper.sh"))
        for bundle in [resigned, forged, edited] {
            let result = try run(command(bundle, hash))
            XCTAssertEqual(result.status, 1)
            XCTAssertTrue(result.output.contains("error: the app on disk was changed or replaced."), result.output)
            XCTAssertNil(read(record))
        }
    }

    /// Through osascript, without the administrator clause, so no password dialog can appear.
    func testStatusAndMessageComeBackThroughOsascript() throws {
        let build = try makeApp("it's \"one\" é", installScript: recorder(status: 3))
        let outcome = AdminShell.osascript(AdminShell.source(command(build, try hash(build))))
        XCTAssertEqual(outcome, .failed("It stopped (here).", status: 3))
    }

    func testOsascriptPassesNothingOn() throws {
        let startup = root.appendingPathComponent("startup.sh")
        try write("echo startup >> '\(record.path)'", to: startup)
        setenv("BASH_ENV", startup.path, 1)
        setenv("BASH_FUNC_/usr/bin/env%%", "() { echo function >> '\(record.path)'; }", 1)
        defer {
            unsetenv("BASH_ENV")
            unsetenv("BASH_FUNC_/usr/bin/env%%")
        }
        try run(["/bin/bash", "-c", "true"], environment: ["BASH_ENV": startup.path])
        XCTAssertEqual(read(record), "startup\n", "the trap works on an ordinary bash")
        try FileManager.default.removeItem(at: record)
        let seen = root.appendingPathComponent("seen")
        // Without the clean start in front, this shows what osascript itself hands on.
        XCTAssertEqual(AdminShell.osascript("do shell script \"/bin/bash -c 'env > \(seen.path)'\""), .finished)
        XCTAssertNil(read(record))
        XCTAssertFalse(try XCTUnwrap(read(seen)).contains("BASH_"))
        XCTAssertEqual(AdminShell.osascript(AdminShell.source(["/bin/bash", "-c", "true"])), .finished)
        XCTAssertNil(read(record))
    }

    func testReadsTheNumberAtTheEnd() {
        XCTAssertEqual(AdminShell.number(from: "0:57: execution error: error: x (y). (3)\n"), 3)
        XCTAssertEqual(AdminShell.number(from: "0:9: execution error: User canceled. (-128)\n"), -128)
        XCTAssertNil(AdminShell.number(from: "osascript: no such thing"))
        XCTAssertEqual(AdminShell.message(from: "0:57: execution error: error: it broke (badly). (3)"), "It broke (badly).")
    }

    /// The disk image carries the same text, because a script cannot take it from the app before the app is checked.
    func testTheDiskImageUsesTheSameRunner() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../tools/make_dmg.sh")
        XCTAssertFalse(HelperInstaller.verifiedRunner.contains("'"))
        XCTAssertTrue(try String(contentsOf: source, encoding: .utf8).contains("RUNNER='\(HelperInstaller.verifiedRunner)'\n"))
    }
}

final class OwnCodeTests: InstallTestCase {
    func testTellsReplacedFromDamaged() throws {
        let build = try makeApp("one")
        let hash = try hash(build)
        XCTAssertEqual(OwnCode.check(bundle: build, hash: hash), .same)
        XCTAssertNil(HelperInstaller.refusal(bundle: build, hash: hash))
        try write("edited", to: build.appendingPathComponent("Contents/Resources/label.txt"))
        XCTAssertEqual(OwnCode.check(bundle: build, hash: hash), .damaged)
        XCTAssertEqual(OwnCode.check(bundle: try makeApp("two"), hash: hash), .replaced)
        XCTAssertEqual(OwnCode.check(bundle: root.appendingPathComponent("gone.app"), hash: hash), .replaced)
        let message = "The app on disk was changed or replaced. Quit and open it again."
        XCTAssertEqual(HelperInstaller.refusal(bundle: try makeApp("three"), hash: hash), message, "a new version dragged over a running app")
        XCTAssertEqual(HelperInstaller.refusal(bundle: build, hash: nil), message)
    }

    /// A program is started, then another validly signed one takes its place on disk. Its hash must never be taken for the
    /// hash of the running one.
    func testHashIsThatOfTheRunningCode() throws {
        var hashes: [String] = []
        for number in 0...1 {
            let source = root.appendingPathComponent("\(number).c")
            try write("#include <unistd.h>\nint number = \(number); int main(void) { for (;;) pause(); return number; }", to: source)
            let tool = root.appendingPathComponent("tool\(number)").path
            let built = try run(["/usr/bin/xcrun", "clang", "-o", tool, source.path], environment: ProcessInfo.processInfo.environment)
            XCTAssertEqual(built.status, 0, built.output)
            hashes.append(try hash(URL(fileURLWithPath: tool)))
        }
        let place = root.appendingPathComponent("running")
        try FileManager.default.copyItem(at: root.appendingPathComponent("tool0"), to: place)
        let process = Process()
        process.executableURL = place
        try process.run()
        defer { process.terminate() }
        var code: SecCode?
        SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: process.processIdentifier] as CFDictionary, [], &code)
        XCTAssertEqual(OwnCode.hash(of: try XCTUnwrap(code)), hashes[0])

        try FileManager.default.removeItem(at: place)
        try FileManager.default.copyItem(at: root.appendingPathComponent("tool1"), to: place)
        SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: process.processIdentifier] as CFDictionary, [], &code)
        XCTAssertNotEqual(OwnCode.hash(of: try XCTUnwrap(code)), hashes[1])
    }
}
