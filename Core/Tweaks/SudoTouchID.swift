import Foundation

/// Touch ID for `sudo`, the way Apple provides for it: one line in `/etc/pam.d/sudo_local`, a file `sudo` includes and
/// system updates leave alone. The scripts take the file's path as `$1`, so tests run them on a copy.
///
/// macOS guards this folder even from root. It asks the user whether an app may administer the computer, but only for an
/// app it can show the question for. A command run through the password dialog is refused without a word (observed on
/// macOS 27.3: "System Policy: deny file-write-create"). Terminal gets the question, so that is where this runs.
///
/// The user pastes the command. A file for Terminal to open would lie in a folder other programs can write to, and one of
/// them could swap it before Terminal reads it. What is pasted holds the whole script and names no file but `sudo_local`.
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

    public static func terminalCommand(enable: Bool, path: String = SudoTouchID.path) -> String {
        RootShell.forTerminal(RootShell.bash(enable ? enableScript : disableScript, [path]))
    }

    private static let prelude = """
    set -e
    umask 022
    file="$1"
    if [ -L "$file" ]; then echo "error: $file is a link, so it was left alone." >&2; exit 1; fi
    if ! new="$(/usr/bin/mktemp "$file.XXXXXX")"; then
        echo "error: macOS did not allow it. Allow Terminal in System Settings > Privacy & Security > Full Disk Access." >&2
        exit 1
    fi
    trap "/bin/rm -f \\"$new\\"" EXIT
    echo "If macOS asks whether Terminal may administer your computer, choose Allow."

    """

    /// Moved into place in one step, so `sudo` never sees a half-written file.
    private static func install(_ done: String) -> String {
        """

        /bin/chmod 444 "$new"
        if [ "$(/usr/bin/id -u)" = 0 ]; then /usr/sbin/chown root:wheel "$new"; fi
        /bin/mv -f "$new" "$file"
        echo "\(done)"
        """
    }

    static let enableScript = prelude + """
    printf "%s\\n%s\\n" "\(marker)" "auth       sufficient     pam_tid.so" > "$new"
    if [ -f "$file" ]; then /bin/cat "$file" >> "$new"; fi
    """ + install("Touch ID for sudo is on.")

    /// Takes out only the Touch ID line, and removes the file if nothing else was in it. `grep` ends with 1 when no line is
    /// left and with 2 or more when it failed, for example on a full disk. The count makes sure that no other line is lost.
    static let disableScript = prelude + """
    if [ ! -f "$file" ]; then echo "Touch ID for sudo is off."; exit 0; fi
    ours="^\(marker)\\$|^auth[[:space:]]+sufficient[[:space:]]+pam_tid\\.so"
    status=0
    /usr/bin/grep -v -E "$ours" "$file" > "$new" || status=$?
    all="$(/usr/bin/grep -c "" "$file" || true)"
    removed="$(/usr/bin/grep -c -E "$ours" "$file" || true)"
    kept="$(/usr/bin/grep -c "" "$new" || true)"
    if [ "$status" -gt 1 ] || [ "$all" != "$((removed + kept))" ]; then
        echo "error: $file could not be rewritten, so it was left as it was." >&2
        exit 1
    fi
    status=0
    /usr/bin/grep -q "[^[:space:]]" "$new" || status=$?
    if [ "$status" = 1 ]; then
        /bin/rm -f "$file"
        echo "Touch ID for sudo is off."
        exit 0
    fi
    [ "$status" = 0 ]
    """ + install("Touch ID for sudo is off.")
}
