import Foundation

/// How a command is started when it is to run as root, from the password dialog or from Terminal.
public enum RootShell {
    /// Other programs of the same user can start this app with variables of their choice, and bash and perl run code that
    /// a variable names. So nothing is passed on, and tools come from the system's own folders.
    public static let clean = ["/usr/bin/env", "-i", "PATH=/usr/bin:/bin:/usr/sbin:/sbin"]

    /// `-p` keeps bash from reading startup files and functions from the environment. The script is part of the command, so
    /// there is no file to swap.
    public static func bash(_ script: String, _ arguments: [String]) -> [String] {
        clean + ["/bin/bash", "-p", "-c", script, "jmacostweaker"] + arguments
    }

    /// The same command for a person to paste into Terminal.
    public static func forTerminal(_ command: [String]) -> String {
        (["/usr/bin/sudo"] + command).map { isPlain($0) ? $0 : quoted($0) }.joined(separator: " ")
    }

    public static func quoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func isPlain(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { byte in
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || "/._-:=".utf8.contains(byte)
        }
    }
}
