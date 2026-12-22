import Foundation

/// Touch ID for `sudo`, the way Apple provides for it: one line in `/etc/pam.d/sudo_local`, a file `sudo` includes and
/// system updates leave alone. The scripts take the file's path as `$1`, so tests run them on a copy.
///
/// macOS guards this folder even from root. It asks the user whether an app may administer the computer, but only for an
/// app it can show the question for. A command run through the password dialog is refused without a word (observed on
/// macOS 27.3: "System Policy: deny file-write-create"). Terminal gets the question, so that is where this runs.
public enum SudoTouchID {
    public static let path = "/etc/pam.d/sudo_local"
    static let marker = "# Added by jMacosTweaker"

    /// Only an active line counts. The template ships with it commented out.
    public static func isEnabled(contents: String?) -> Bool {
        (contents ?? "").split(separator: "\n").contains { line in
            let words = line.split(whereSeparator: \.isWhitespace)
            return words.count >= 3 && words[0] == "auth" && words[1] == "sufficient" && words[2].hasPrefix("pam_tid.so")
        }
    }

    /// A file for Terminal to open. It says what it does, runs one script through `sudo` and explains a refusal.
    public static func terminalScript(enable: Bool, path: String = SudoTouchID.path) -> String {
        """
        #!/bin/bash
        clear
        echo "jMacosTweaker: turning Touch ID for sudo \(enable ? "on" : "off")."
        echo "This changes one line in \(path)."
        echo
        echo "1. Enter your password. Nothing shows while you type."
        echo "2. If macOS asks whether Terminal may administer your computer, choose Allow."
        echo
        if sudo /bin/bash -c '\((enable ? enableScript : disableScript).replacingOccurrences(of: "'", with: "'\\''"))' jmacostweaker '\(path)'; then
            echo "Done. You can close this window."
        else
            echo
            echo "It did not work. If macOS refused, allow Terminal under"
            echo "System Settings > Privacy & Security > Full Disk Access, and try again."
        fi
        rm -f "$0"
        """
    }

    private static let prelude = """
    set -e
    umask 022
    file="$1"
    if [ -L "$file" ]; then echo "error: $file is a link, so it was left alone." >&2; exit 1; fi
    new="$(/usr/bin/mktemp "$file.XXXXXX")"
    trap '/bin/rm -f "$new"' EXIT

    """

    /// Moved into place in one step, so `sudo` never sees a half-written file.
    private static let install = """

    /bin/chmod 444 "$new"
    if [ "$(/usr/bin/id -u)" = 0 ]; then /usr/sbin/chown root:wheel "$new"; fi
    /bin/mv -f "$new" "$file"
    """

    public static let enableScript = prelude + """
    printf '%s\\n%s\\n' '\(marker)' 'auth       sufficient     pam_tid.so' > "$new"
    if [ -f "$file" ]; then /bin/cat "$file" >> "$new"; fi
    """ + install

    /// Takes out only the Touch ID line, and removes the file if nothing else was in it.
    public static let disableScript = prelude + """
    [ -f "$file" ] || exit 0
    /usr/bin/grep -v -E '^\(marker)$|^auth[[:space:]]+sufficient[[:space:]]+pam_tid\\.so' "$file" > "$new" || true
    if ! /usr/bin/grep -q '[^[:space:]]' "$new"; then /bin/rm -f "$file"; exit 0; fi
    """ + install
}
