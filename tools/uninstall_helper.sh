#!/bin/bash -p
# Removes the privileged helper and returns fans and charging to system control.
#
#   sudo "/Library/Application Support/jMacosTweaker/uninstall_helper.sh" [--remove-app] [--force]
#
# The daemon restores defaults on SIGTERM before it exits. If it leaves a restore record, something may not be back to
# normal. Then nothing is removed, the helper is started again so it can try again, and the exit status is 3. --force
# removes it anyway but keeps the record, and a helper installed later finishes the job.
#
# The app stays unless you pass --remove-app. Moving the app to the Trash does not remove the helper; this does, also then.
set -euo pipefail
# sudo keeps the caller's PATH, and that can name folders the user can write to.
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

die() { echo "error: $*" >&2; exit 1; }

ROOT="" LAUNCHCTL=/bin/launchctl
if [ "$(id -u)" -ne 0 ]; then
    # Tests run all of this as an ordinary user on a scratch folder, with a stand-in for launchctl. Root never gets here.
    [ -n "${JMACOSTWEAKER_TEST_ROOT:-}" ] || die "run this with sudo"
    ROOT="$JMACOSTWEAKER_TEST_ROOT" LAUNCHCTL="$JMACOSTWEAKER_TEST_ROOT/launchctl"
fi

LABEL=com.jmacostweaker.helper
APP_ID=com.jmacostweaker.app
APP="$ROOT/Applications/Gliese.app"
FORMER_APP="$ROOT/Applications/jMacosTweaker.app"
HELPER="$ROOT/Library/PrivilegedHelperTools/$LABEL"
PLIST="$ROOT/Library/LaunchDaemons/$LABEL.plist"
SUPPORT="$ROOT/Library/Application Support/jMacosTweaker"
RECORD="$SUPPORT/restore-journal.json"
LIMIT="$SUPPORT/charge-limit.json"

REMOVE_APP=0
FORCE=0
for option in "$@"; do
    case "$option" in
        --remove-app) REMOVE_APP=1 ;;
        --force) FORCE=1 ;;
        *) die "unknown option: $option" ;;
    esac
done

# In one block, which bash reads to the end before it starts: this file is among the things it removes.
{
    if "$LAUNCHCTL" print "system/$LABEL" > /dev/null 2>&1; then
        "$LAUNCHCTL" bootout "system/$LABEL" || true
        # The daemon hands fans and charging back as it exits. Without waiting for that, the record below was still there
        # and the warning about it was false.
        for _ in $(seq 1 20); do
            "$LAUNCHCTL" print "system/$LABEL" > /dev/null 2>&1 || break
            sleep 0.5
        done
    fi

    # A charge limit below 80% stays when the daemon ends, because it should last through restarts. The helper itself knows
    # how to give back the one from before.
    [ ! -f "$LIMIT" ] || "$HELPER" --undo-charge-limit || true

    if { [ -f "$RECORD" ] || [ -f "$LIMIT" ]; } && [ "$FORCE" -eq 0 ]; then
        [ ! -f "$PLIST" ] || "$LAUNCHCTL" bootstrap system "$PLIST" || true
        echo "error: the helper could not confirm that fans and charging are back to normal, so it was not removed. Try again, or restart the Mac first. To remove it anyway, add --force." >&2
        exit 3
    fi

    rm -f "$PLIST" "$HELPER"
    if [ -f "$RECORD" ] || [ -f "$LIMIT" ]; then
        find "$SUPPORT" -mindepth 1 -maxdepth 1 ! -name "$(basename "$RECORD")" ! -name "$(basename "$LIMIT")" -exec rm -rf {} +
        echo "warning: fans or charging may not be back to normal. If so, restart the Mac." >&2
        echo "The restore record stays in $SUPPORT. Installing the helper again puts back what it had changed." >&2
    else
        rm -rf "${SUPPORT:?}"
    fi

    is_this_app() { [ "$(plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2> /dev/null || true)" = "$APP_ID" ]; }
    # The name up to version 0.3.4.
    if [ "$REMOVE_APP" -eq 1 ] && is_this_app "$FORMER_APP"; then rm -rf "${FORMER_APP:?}"; fi
    if [ "$REMOVE_APP" -eq 0 ]; then
        echo "Helper removed. The app is still in /Applications."
    elif is_this_app "$APP"; then
        rm -rf "${APP:?}"
        echo "Helper and app removed."
    else
        echo "Helper removed. $APP was not found, or is something else and stays."
    fi
    exit 0
}
