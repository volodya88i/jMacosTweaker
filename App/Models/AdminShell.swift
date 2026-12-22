import Foundation

/// Runs one command as root after macOS has asked for an administrator password in its own dialog, through
/// `do shell script … with administrator privileges`. This app never sees or stores the password.
enum AdminShell {
    enum Outcome: Equatable, Sendable {
        case finished
        case cancelled
        case failed(String)
    }

    /// Runs out of process, so the window does not freeze while the dialog is open.
    static func run(_ command: [String], prompt: String) async -> Outcome {
        let shell = command.map(shellQuoted).joined(separator: " ")
        let script = "do shell script \(appleScriptString(shell)) with prompt \(appleScriptString(prompt)) with administrator privileges"
        return await Task.detached { osascript(script) }.value
    }

    private static func osascript(_ script: String) -> Outcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return .failed(String(localized: "The command could not be started."))
        }
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return .finished }
        let text = String(decoding: data, as: UTF8.self)
        // -128 is "User canceled" from the password dialog.
        if text.contains("(-128)") { return .cancelled }
        return .failed(message(from: text))
    }

    /// Scripts report problems as "error: …". osascript wraps that in its own prefix and an error number.
    static func message(from text: String) -> String {
        if let range = text.range(of: "error: ", options: .backwards) {
            var message = String(text[range.upperBound...])
            if let end = message.range(of: " (", options: .backwards) { message = String(message[..<end.lowerBound]) }
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed.prefix(1).uppercased() + trimmed.dropFirst() }
        }
        return String(localized: "The command stopped with an error.")
    }

    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptString(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
