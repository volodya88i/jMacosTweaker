#!/bin/bash
# Signs a finished disk image with the project's own release key, then checks the signature the way a user does.
#
#   tools/sign_release.sh <image.dmg> <private key>
#
# Writes <image.dmg>.sig. Upload it to the release together with the image and <image.dmg>.sha256.
#
# This is not Apple's signing, and macOS does not look at it. It lets people see that an image comes from whoever made the
# earlier ones, even if the GitHub account was taken over. That only holds while the key is not on GitHub and not on a Mac
# that others can use. This script never makes, copies or keeps a key. To make one, once:
#
#   1. Connect a disk that is otherwise kept in a drawer, and choose a long passphrase when asked:
#        ssh-keygen -t ed25519 -C "Gliese releases" -f /Volumes/<disk>/gliese-release
#   2. Put the public half into the source. It is not a secret:
#        echo "gliese $(cut -d' ' -f1,2 /Volumes/<disk>/gliese-release.pub)" > tools/allowed_signers
#   3. Add tools/allowed_signers to tools/export_manifest.txt, and the command this script prints to the README. Publish the
#      line in a second place too, so that nobody can change it everywhere at once. From then on tools/make_dmg.sh mentions
#      the signature in Install.txt.
#   4. Keep a second copy of the key on another disk. If the key is lost, users have to trust a new one.
set -euo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

die() { echo "error: $*" >&2; exit 1; }
[ $# -eq 2 ] || { echo "usage: $0 <image.dmg> <private key>" >&2; exit 2; }
IMAGE="$1"
KEY="$2"
SIGNERS="$(dirname "$0")/allowed_signers"
WHO=gliese
USE=gliese-release

[ -f "$IMAGE" ] || die "image not found: $IMAGE"
[ -f "$KEY" ] || die "key not found: $KEY. The comment at the top of this script says how to make one."
[ -f "$SIGNERS" ] || die "$SIGNERS is missing. The comment at the top of this script says how to make it."
[ -f "$IMAGE.sha256" ] || die "$IMAGE.sha256 is missing. Make the image with tools/make_dmg.sh."
(cd "$(dirname "$IMAGE")" && shasum -a 256 -c "$(basename "$IMAGE").sha256" > /dev/null) || die "the image is not the one its .sha256 file was made for."

rm -f "$IMAGE.sig"
ssh-keygen -q -Y sign -f "$KEY" -n "$USE" "$IMAGE"
if ! ssh-keygen -q -Y verify -f "$SIGNERS" -I "$WHO" -n "$USE" -s "$IMAGE.sig" < "$IMAGE"; then
    rm -f "$IMAGE.sig"
    die "the signature does not fit $SIGNERS. Is this the right key?"
fi

NAME="$(basename "$IMAGE")"
cat <<DONE
Signed: $IMAGE.sig

For users, in the folder with $NAME and $NAME.sig:

  echo '$(grep "^$WHO " "$SIGNERS" | sed -n 1p)' > allowed_signers
  ssh-keygen -Y verify -f allowed_signers -I $WHO -n $USE -s "$NAME.sig" < "$NAME"

It must answer: Good "$USE" signature for $WHO
DONE
