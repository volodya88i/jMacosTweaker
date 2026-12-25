#!/bin/bash -p
# Installs the app and its privileged helper. Run it yourself with sudo; the app never asks for your password.
#
#   sudo tools/install_helper.sh <path to Gliese.app> [--allow-unverified-control | --verified-only] [--expect-cdhash <hash>]
#
# Installs:
#   /Applications/Gliese.app                              owned by root, so its identity can be trusted
#   /Library/PrivilegedHelperTools/com.jmacostweaker.helper      the root daemon
#   /Library/LaunchDaemons/com.jmacostweaker.helper.plist        starts it at boot
#   /Library/Application Support/jMacosTweaker/pinned-client.json   the app's code hash and path
#   /Library/Application Support/jMacosTweaker/uninstall_helper.sh  removes all of this, from a folder only root can change
#
# Up to version 0.3.4 the app was called jMacosTweaker. That copy in /Applications is replaced by this one. The identifiers and
# folders above keep the old name, so that settings, the helper and what it has to put back carry over.
#
# Run it again after every rebuild or update, because the pinned hash changes. If anything fails, what was installed before
# is put back.
#
# --allow-unverified-control lets the helper write fan and charge keys on a Mac and macOS version where that has not
# been verified. Only use it for a deliberate on-device test. Later installs keep it, as long as the Mac model and the
# macOS major version are the ones it was given for. --verified-only, or removing the helper, takes it away.
#
# --expect-cdhash refuses any app but the one with this code hash. The app passes its own, so what gets installed is the
# build that is running, even if its folder is changed while macOS waits for the password. The disk image passes the hash
# of the app it was made with.
#
# Everything that decides trust is checked on a root-owned copy, never on the source. The source is usually in a folder
# the user can write to, so another process could swap it between a check and the copy.
set -euo pipefail
# sudo keeps the caller's PATH, and that can name folders the user can write to.
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 022

die() { echo "error: $*" >&2; exit 1; }

ROOT="" OWNER=root:wheel LAUNCHCTL=/bin/launchctl PAUSE=2
if [ "$(id -u)" -ne 0 ]; then
    # Tests run all of this as an ordinary user on a scratch folder, with a stand-in for launchctl. Root never gets here.
    [ -n "${JMACOSTWEAKER_TEST_ROOT:-}" ] || die "run this with sudo"
    ROOT="$JMACOSTWEAKER_TEST_ROOT" OWNER="$(id -u):$(id -g)" LAUNCHCTL="$JMACOSTWEAKER_TEST_ROOT/launchctl" PAUSE=0
fi

LABEL=com.jmacostweaker.helper
APP_ID=com.jmacostweaker.app
APP_DEST="$ROOT/Applications/Gliese.app"
FORMER_APP="$ROOT/Applications/jMacosTweaker.app"
HELPER_DEST="$ROOT/Library/PrivilegedHelperTools/$LABEL"
PLIST_DEST="$ROOT/Library/LaunchDaemons/$LABEL.plist"
SUPPORT="$ROOT/Library/Application Support/jMacosTweaker"
PIN="$SUPPORT/pinned-client.json"
FLAG="$SUPPORT/allow-unverified-control"
UNINSTALLER="$SUPPORT/uninstall_helper.sh"

[ $# -ge 1 ] || die "usage: sudo $0 <path to Gliese.app> [--allow-unverified-control | --verified-only] [--expect-cdhash <hash>]"
APP_SOURCE="${1%/}"
shift
ALLOW_UNVERIFIED=keep
EXPECTED_CDHASH=""
while [ $# -gt 0 ]; do
    case "$1" in
        --allow-unverified-control) ALLOW_UNVERIFIED=1 ;;
        --verified-only) ALLOW_UNVERIFIED=0 ;;
        --expect-cdhash) [ $# -ge 2 ] || die "--expect-cdhash needs a value"; EXPECTED_CDHASH="$2"; shift ;;
        *) die "unknown option: $1" ;;
    esac
    shift
done
[ -d "$APP_SOURCE" ] || die "app not found: $APP_SOURCE"

# The app is universal, and each architecture has a code hash of its own. This is the one the Mac runs, also when this
# script was started from a Terminal that runs in Rosetta.
ARCH=x86_64
[ "$(sysctl -n hw.optional.arm64 2> /dev/null || true)" != 1 ] || ARCH=arm64

# codesign compares, rather than this script comparing what codesign prints: names inside a bundle can hold line breaks, and
# with them a made-up line for the hash.
is_build() { codesign --verify --strict --deep -a "$ARCH" -R="cdhash H\"$2\"" "$1" 2> /dev/null; }

# A private, root-only staging folder. Nothing in it can change after the copy. It is on the same volume as the places
# below, so a file is moved into place in one step.
STAGE="$(mktemp -d "$ROOT/private/tmp/jmacostweaker-install.XXXXXX")"
CHANGING=0
WAS_LOADED=0
finish() {
    local status=$?
    trap - EXIT
    # A second Ctrl-C or a closed window must not stop the way back.
    trap '' HUP INT TERM
    set +e
    if [ "$CHANGING" -eq 1 ] && ! put_back; then
        echo "The previous installation could not be put back. Its files are in $STAGE/old." >&2
    else
        rm -rf "${STAGE:?}"
    fi
    exit "$status"
}
trap finish EXIT
trap 'exit 1' HUP INT TERM
chmod 700 "$STAGE"

STAGED="$STAGE/Gliese.app"
ditto --norsrc "$APP_SOURCE" "$STAGED"

STAGED_HELPER="$STAGED/Contents/MacOS/jmacostweaker-helper"
[ -f "$STAGED_HELPER" ] || die "helper binary not found inside the app. Build the Release configuration."
[ -f "$STAGED/Contents/Resources/uninstall_helper.sh" ] || die "the uninstaller was not found inside the app. Rebuild it."

# The signature must be intact: a modified bundle could still carry the pinned binary.
codesign --verify --strict --deep "$STAGED" 2> /dev/null || die "the app's signature does not verify. Rebuild it."
codesign --verify --strict "$STAGED_HELPER" 2> /dev/null || die "the helper's signature does not verify. Rebuild the app."
codesign --verify -R="identifier \"$APP_ID\"" "$STAGED" 2> /dev/null || die "this is not Gliese ($APP_ID)."
if [ -n "$EXPECTED_CDHASH" ]; then
    CDHASH="$EXPECTED_CDHASH"
else
    CDHASH="$(sed -n 's/^CDHash=//p' <<< "$(codesign -dvvv -a "$ARCH" "$STAGED" 2>&1)" | sed -n 1p)"
fi
[[ "$CDHASH" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || die "could not read the app's code hash"
is_build "$STAGED" "$CDHASH" || die "the app on disk was changed or replaced. Quit and open it again."
# Output is captured first: with pipefail, grep -q closing the pipe early can fail the whole pipeline.
SIGNATURE="$(codesign -dv "$STAGED" 2>&1 || true)"
HELPER_SIGNATURE="$(codesign -dv "$STAGED_HELPER" 2>&1 || true)"
ENTITLEMENTS="$(codesign -d --entitlements - "$STAGED" 2>&1 || true)"
HARDENED='^CodeDirectory .* flags=0x[0-9a-f]+\([^)]*runtime'
grep -qE "$HARDENED" <<< "$SIGNATURE" || die "the app is not signed with the hardened runtime."
grep -qE "$HARDENED" <<< "$HELPER_SIGNATURE" || die "the helper is not signed with the hardened runtime."
# A debuggable client could be taken over by any process of the same user, so it cannot be trusted.
if grep -q "get-task-allow" <<< "$ENTITLEMENTS"; then
    die "this is a debuggable build. Install a Release build."
fi

# The app has no links. codesign accepts one in place of the signature's folder, and that would lie outside this copy.
LINK="$(find "$STAGED" ! -type f ! -type d -print -quit)"
[ -z "$LINK" ] || die "the app contains a link. Download it again."

xattr -dr com.apple.quarantine "$STAGED" 2> /dev/null || true
# A signature does not cover owners and permissions. A set-user-ID bit that came along would now mean root.
chown -R "$OWNER" "$STAGED"
chmod -RN "$STAGED"
chmod -R u=rwX,go=rX "$STAGED"
# A fresh modification date makes Finder and the Dock pick up a changed icon instead of a cached one.
touch "$STAGED"

is_this_app() {
    [ ! -L "$1" ] && [ "$(plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2> /dev/null || true)" = "$APP_ID" ]
}

# Whatever else has this name is somebody's own, and stays.
if [ -e "$APP_DEST" ] || [ -L "$APP_DEST" ]; then
    if ! is_this_app "$APP_DEST"; then
        die "$APP_DEST is something else, not this app. Move it to another folder and install again."
    fi
    LOCKED="$(find "$APP_DEST" -flags +uchg,schg -print -quit)"
    [ -z "$LOCKED" ] || die "$APP_DEST is locked. Unlock it in the Finder with Get Info and install again."
fi

# Everything new is made here first, so that a full disk or a mistake shows before anything is replaced.
NEW="$STAGE/new"
mkdir "$NEW"
install -m 755 "$STAGED_HELPER" "$NEW/helper"
xattr -c "$NEW/helper" 2> /dev/null || true
install -m 755 "$STAGED/Contents/Resources/uninstall_helper.sh" "$NEW/uninstaller"

# Interactive, not Background: a background job gets the least processor time exactly when the Mac is busy and hot. Measured
# with every core taken, a 1 s timer ran 5 times in 20 s as Background and 20 times without that limit.
# Written here rather than copied, so a file in a user-writable folder can never become a root LaunchDaemon.
cat > "$NEW/plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$HELPER_DEST</string>
    </array>
    <key>MachServices</key>
    <dict>
        <key>$LABEL</key>
        <true/>
    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
PLIST
plutil -lint "$NEW/plist" > /dev/null || die "the LaunchDaemon file is not valid"

printf '{"cdhash":"%s","path":"%s"}\n' "$CDHASH" "$APP_DEST/Contents/MacOS/Gliese" > "$NEW/pin"

# The flag holds what it was given for, such as "Mac16,5 27", and the helper checks that too. An empty flag is from version
# 0.3.1 or earlier. It does not say which Mac it was for, so it no longer counts.
THIS_MAC="$(sysctl -n hw.model) $(sw_vers -productVersion | cut -d. -f1)"
if [ "$ALLOW_UNVERIFIED" = keep ]; then
    ALLOW_UNVERIFIED=0
    if [ -f "$FLAG" ]; then
        GIVEN_FOR="$(cat "$FLAG")"
        if [ "$GIVEN_FOR" = "$THIS_MAC" ]; then
            ALLOW_UNVERIFIED=1
        else
            echo "note: unverified control was allowed for ${GIVEN_FOR:-a Mac that was not named}, and this is $THIS_MAC, so it is off again."
        fi
    fi
fi
if [ "$ALLOW_UNVERIFIED" -eq 1 ]; then
    printf '%s\n' "$THIS_MAC" > "$NEW/flag"
    echo "note: unverified control is ON for $THIS_MAC. Remove it by running this script again with --verified-only."
fi
chown -R "$OWNER" "$NEW"
chmod 644 "$NEW/plist" "$NEW/pin"
[ ! -f "$NEW/flag" ] || chmod 644 "$NEW/flag"

# Copies, not the files themselves: a running app whose files are moved away loses its identity for the helper, even when
# the same build then takes their place.
PLACES=("$APP_DEST" "$HELPER_DEST" "$PLIST_DEST" "$PIN" "$FLAG" "$UNINSTALLER")
# The copy under the former name goes, unless it is locked. Two copies would share one set of settings.
if is_this_app "$FORMER_APP"; then
    if [ -n "$(find "$FORMER_APP" -flags +uchg,schg -print -quit)" ]; then
        echo "note: $FORMER_APP is locked and stays. It is the same app under its former name, so remove it yourself."
    else
        PLACES+=("$FORMER_APP")
    fi
fi
for i in "${!PLACES[@]}"; do
    mkdir -p "$STAGE/old/$i"
    [ ! -e "${PLACES[$i]}" ] || ditto "${PLACES[$i]}" "$STAGE/old/$i/${PLACES[$i]##*/}"
done
# The app could have been exchanged since the look at it above, and root may put this copy back.
for copy in "$STAGE/old/0/${APP_DEST##*/}" "$STAGE/old/6/${FORMER_APP##*/}"; do
    if [ -e "$copy" ] && ! is_this_app "$copy"; then
        die "another program changed ${APP_DEST%/*}/${copy##*/} during the installation. Try again."
    fi
done

loaded() { "$LAUNCHCTL" print "system/$LABEL" > /dev/null 2>&1; }

unload() {
    # The daemon hands everything back to the system on SIGTERM.
    "$LAUNCHCTL" bootout "system/$LABEL" || true
    # bootout can return before the service is gone, and bootstrap then fails with an I/O error.
    for _ in $(seq 1 20); do
        loaded || break
        sleep 0.5
    done
}

load() {
    for attempt in 1 2 3 4 5; do
        ! "$LAUNCHCTL" bootstrap system "$PLIST_DEST" || return 0
        [ "$attempt" -eq 5 ] || sleep "$PAUSE"
    done
    return 1
}

put_back() {
    local failed=0 old
    ! loaded || unload
    for i in "${!PLACES[@]}"; do
        rm -rf "${PLACES[$i]:?}" || { failed=1; continue; }
        old="$STAGE/old/$i/${PLACES[$i]##*/}"
        [ ! -e "$old" ] || mv -f "$old" "${PLACES[$i]%/*}/" || failed=1
    done
    rmdir "$SUPPORT" 2> /dev/null
    [ "$WAS_LOADED" -eq 0 ] || load || failed=1
    [ "$failed" -eq 0 ] && echo "The installation was undone."
}

if loaded; then WAS_LOADED=1; fi
CHANGING=1
[ "$WAS_LOADED" -eq 0 ] || unload

mkdir -p "$ROOT/Library/PrivilegedHelperTools" "$SUPPORT"
chown "$OWNER" "$SUPPORT"
chmod 755 "$SUPPORT"

# Any administrator's process can rename and add things in /Applications. So nothing there is created or changed step by
# step: the finished, checked copy is moved in, and what then lies there is checked again. Moves name the folder, not the
# app: given the app's path, mv would follow a link that somebody just put there, and root would write wherever it leads.
{ rm -rf "${APP_DEST:?}" && mv -f "$STAGED" "${APP_DEST%/*}/"; } || die "macOS did not allow replacing $APP_DEST."
STRAY="$(find "$APP_DEST" \( ! -user "${OWNER%%:*}" -o -perm +7022 -o -acl \) -print -quit || echo unreadable)"
if [ -L "$APP_DEST" ] || [ -n "$STRAY" ] || ! is_build "$APP_DEST" "$CDHASH"; then
    die "another program changed $APP_DEST during the installation. Try again."
fi

mv -f "$NEW/helper" "$HELPER_DEST"
mv -f "$NEW/plist" "$PLIST_DEST"
mv -f "$NEW/pin" "$PIN"
mv -f "$NEW/uninstaller" "$UNINSTALLER"
if [ -f "$NEW/flag" ]; then mv -f "$NEW/flag" "$FLAG"; else rm -f "$FLAG"; fi

[ "${#PLACES[@]}" -le 6 ] || rm -rf "${FORMER_APP:?}" || die "macOS did not allow removing $FORMER_APP."

load || die "launchd would not load the helper. Try again in a minute, or restart the Mac first."
CHANGING=0
echo "Installed. Pinned code hash: $CDHASH"
# Not the copy inside the app: any administrator's process could put another app in its place.
echo "Undo with: /usr/bin/sudo \"$UNINSTALLER\""
