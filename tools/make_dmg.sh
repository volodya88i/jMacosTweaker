#!/bin/bash
# Packs a built app into a disk image with an Applications link, a one-step installer and install notes. Writes the image's
# SHA-256 next to it. tools/sign_release.sh signs the image.
#
#   tools/make_dmg.sh <path to Gliese.app> <output.dmg>
#
# "Install Gliese.command" runs the app's own install_helper.sh as root, from a private copy of the app that has been
# compared with the code hash written into the installer here. That script copies the app to /Applications, clears the
# quarantine flag, installs the helper and pins this build. The password prompt comes from sudo in Terminal; the app never
# asks for it.
set -euo pipefail

[ $# -eq 2 ] || { echo "usage: $0 <path to Gliese.app> <output.dmg>" >&2; exit 2; }
APP="$1"
OUT="$2"
[ -d "$APP" ] || { echo "error: app not found: $APP" >&2; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"

STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE:?}"' EXIT
ditto --norsrc --noextattr "$APP" "$STAGE/Gliese.app"
ln -s /Applications "$STAGE/Applications"

# Each architecture has a code hash of its own. codesign confirms the value that was read from its output.
cdhash() {
    local hash
    hash="$(sed -n 's/^CDHash=//p' <<< "$(codesign -dvvv -a "$1" "$STAGE/Gliese.app" 2>&1)" | sed -n 1p)"
    codesign --verify --strict --deep -a "$1" -R="cdhash H\"$hash\"" "$STAGE/Gliese.app" || return 1
    echo "$hash"
}
ARM64="$(cdhash arm64)"
X86_64="$(cdhash x86_64)"

INSTALLER="$STAGE/Install Gliese.command"
cat > "$INSTALLER" <<'INSTALL'
#!/bin/bash -p
# Installs Gliese from this disk image: the app into /Applications, and the fan control helper.
# The same steps as tools/install_helper.sh in the source, which this runs from the app inside the image.
set -euo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HERE/Gliese.app"
[ -d "$APP" ] || { echo "The app was not found next to this installer. Open the disk image again."; exit 1; }

# The app this installer was made with. Nothing else gets installed.
ARCH=x86_64 HASH=X86_64_HASH
if [ "$(sysctl -n hw.optional.arm64 2> /dev/null || true)" = 1 ]; then ARCH=arm64 HASH=ARM64_HASH; fi

echo "This installs Gliese into /Applications, with the helper that fan control needs."
echo "macOS asks for your password once, for sudo. Gliese itself never asks for it."
echo

# A running copy would keep the old build, which the helper no longer accepts after this. Fans go back to macOS when it quits.
# Up to version 0.3.4 the app was called jMacosTweaker.
for name in Gliese jMacosTweaker; do
    if pgrep -x "$name" > /dev/null; then
        killall "$name" 2> /dev/null || true
        for _ in 1 2 3 4 5 6 7 8; do
            pgrep -x "$name" > /dev/null || break
            sleep 0.5
        done
    fi
done

# The image could be swapped while sudo waits for the password. So root takes a private copy of the app first, and runs the
# script in it only if the copy has the hash above.
RUNNER='set -e
umask 077
stage="$(/usr/bin/mktemp -d /private/tmp/jmacostweaker-run.XXXXXX)"
trap "/bin/rm -rf \"${stage:?}\"" EXIT
cd "$stage"
/usr/bin/ditto --norsrc "$1" Gliese.app
if ! /usr/bin/codesign --verify --strict --deep -a "$2" -R="cdhash H\"$3\"" Gliese.app 2> /dev/null; then
    echo "error: the app on disk was changed or replaced. Quit and open it again." >&2
    exit 1
fi
script="Gliese.app/Contents/Resources/$4"
shift 4
/bin/bash -p "$script" "$@"'
if ! /usr/bin/sudo /usr/bin/env -i PATH="$PATH" /bin/bash -p -c "$RUNNER" jmacostweaker \
    "$APP" "$ARCH" "$HASH" install_helper.sh Gliese.app --expect-cdhash "$HASH"; then
    echo
    echo "Gliese was not installed. If this happens again, download the disk image again."
    exit 1
fi
open /Applications/Gliese.app
echo
echo "Done. Gliese is in the menu bar. You can close this window and eject the disk image."
INSTALL
sed -i '' -e "s/=X86_64_HASH\$/=$X86_64/" -e "s/=ARM64_HASH;/=$ARM64;/" "$INSTALLER"
if grep -q '_HASH' "$INSTALLER"; then echo "error: the code hash was not written into the installer" >&2; exit 1; fi
chmod 755 "$INSTALLER"

cat > "$STAGE/Install.txt" <<'NOTES'
FIRST: check the download, before you open anything else here

Gliese is not notarized, so macOS cannot tell you who made this image. Check it yourself. In Terminal:

   shasum -a 256 ~/Downloads/IMAGE

Compare the result with the SHA-256 on the release page, all of it:

   https://github.com/volodya88i/Gliese/releases/tag/vVERSION

If they differ, do not open anything. Move the image to the Trash and download it again.
This shows that you have the file from that page. It does not show who put it there.
SIGNED
THEN: install

Recommended: double-click "Install Gliese.command".
It copies the app to Applications, installs the helper that fan control needs, and opens the app. Terminal asks for your
password once, for sudo. Gliese itself never asks for it.

macOS stops the installer the first time. If the check above was fine:
1. Double-click the installer, and click Done in the warning. Do not move it to the Trash.
2. Open System Settings > Privacy & Security, scroll down to Security and click Open Anyway.
3. Confirm with your password.

If that does not help, run the same installer from Terminal:

   /bin/bash -p "/Volumes/Gliese VERSION/Install Gliese.command"

Monitoring only, without the helper:
1. Drag Gliese to Applications.
2. Run this in Terminal, because macOS blocks unnotarized apps at first:

   xattr -dr com.apple.quarantine /Applications/Gliese.app

3. Open Gliese. It lives in the menu bar and has no Dock icon. To add the helper later, use Install Helper… in Settings.

Updating: check the new image, then run its installer. The helper accepts only the build it pinned, so every update needs it.

Removing: use Remove Helper… in Settings before you move the app to the Trash. The Trash alone leaves the helper running. If
the app is already gone, run this in Terminal:

   /usr/bin/sudo "/Library/Application Support/jMacosTweaker/uninstall_helper.sh"

License: free to use, change and share with credit, not for sale. The terms:

   https://github.com/volodya88i/Gliese/blob/main/LICENSE
NOTES
# The key itself stays out of the image: a forged image would bring its own.
if [ -f "$(dirname "$0")/allowed_signers" ]; then
    cat > "$STAGE/signed" <<'SIGNED'

The image is also signed with the project's own key. That is the stronger check, because the key is not on GitHub. The
README of the project has the key and the command. Download IMAGE.sig from the release page for it.

SIGNED
    sed -i '' -e "/^SIGNED\$/r $STAGE/signed" "$STAGE/Install.txt"
    rm "$STAGE/signed"
fi
sed -i '' -e "s/^SIGNED\$//" -e "s/VERSION/$VERSION/g" -e "s/IMAGE/$(basename "$OUT")/g" "$STAGE/Install.txt"

rm -f "$OUT" "$OUT.sha256" "$OUT.sig"
hdiutil create -quiet -volname "Gliese $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 "$OUT"
hdiutil verify -quiet "$OUT"
# With the bare file name, so that `shasum -a 256 -c` works in any folder that holds both files.
(cd "$(dirname "$OUT")" && shasum -a 256 "$(basename "$OUT")" > "$(basename "$OUT").sha256")
echo "Created $OUT"
cat "$OUT.sha256"
