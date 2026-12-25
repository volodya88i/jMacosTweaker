import Core
import Foundation

/// Runs one command as root after macOS has asked for an administrator password in its own dialog, through
/// `do shell script … with administrator privileges`. This app never sees or stores the password.
enum AdminShell {
    enum Outcome: Equatable, Sendable {
        case finished
        case cancelled
        /// What went wrong, and the command's exit status if it ran.
        case failed(String, status: Int?)
    }

    /// Runs out of process, so the window does not freeze while the dialog is open.
    static func run(_ command: [String], prompt: String) async -> Outcome {
        let script = source(command) + " with prompt \(appleScriptString(prompt)) with administrator privileges"
        return await Task.detached { osascript(script) }.value
    }

    static func source(_ command: [String]) -> String {
        let clean = command.starts(with: RootShell.clean) ? command : RootShell.clean + command
        return "do shell script \(appleScriptString(clean.map(RootShell.quoted).joined(separator: " ")))"
    }

    static func osascript(_ script: String) -> Outcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        // macOS hands these variables on to the root process, where `sh` starts before `env` can drop them. osascript needs
        // none: it asks the system for the user and the home folder, and the dialog belongs to the login session.
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return .failed(String(localized: "The command could not be started."), status: nil)
        }
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return .finished }
        let text = String(decoding: data, as: UTF8.self)
        let number = number(from: text)
        // -128 is "User canceled" from the password dialog.
        return number == -128 ? .cancelled : .failed(message(from: text), status: number)
    }

    /// osascript ends its message with the command's exit status, or with its own error number, in parentheses.
    static func number(from text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "(") else { return nil }
        return Int(trimmed[trimmed.index(after: open)...].dropLast())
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

    static func appleScriptString(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
