#!/usr/bin/env bash
# release.sh: publish a signed setup-kit release that boxes install with
#   sudo wyse-doctor --update
#
#   tools/release.sh --init-key        once: make the signing key, write files/kit-signers
#   tools/release.sh                   build, sign and publish v<SETUP_VERSION>
#   tools/release.sh --dry-run DIR     build and sign into DIR only (for testing)
#
# Before a release: bump SETUP_VERSION in setup-wyse.sh (YYYY.MM.DD, or YYYY.MM.DD.N for a
# second release that day), set UPDATE_PHASES if the change needs more than
# tools,schedule, commit and push. Boxes only accept bundles signed by a key in the
# kit-signers file they already have, so keep the private key safe (passphrase!).
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=${KIT_REPO:-WISPR-lab/remote-isdi-setup}
KEY=${WYSE_KIT_KEY:-$HOME/.ssh/wyse-kit-signing}
SIGNERS=files/kit-signers

die() { echo "release: $*" >&2; exit 1; }

if [[ ${1:-} == --init-key ]]; then
  [[ -e $KEY ]] && die "$KEY already exists"
  echo "Creating the kit signing key $KEY. Choose a passphrase (you type it at each release)."
  ssh-keygen -t ed25519 -f "$KEY" -C "wyse-kit-signing"
  printf 'wyse-kit namespaces="wyse-kit" %s\n' "$(cut -d' ' -f1,2 "$KEY.pub")" >"$SIGNERS"
  echo "Wrote $SIGNERS. Commit it, and deploy the kit to each box once by hand (setup-wyse.sh"
  echo "--only tools); from then on: sudo wyse-doctor --update."
  exit 0
fi

DRY=""
[[ ${1:-} == --dry-run ]] && { DRY=${2:?--dry-run needs a directory}; }
VER=$(sed -n 's/^SETUP_VERSION=//p' setup-wyse.sh)
[[ $VER =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]{2}(\.[0-9]+)?$ ]] || die "SETUP_VERSION '$VER' is not YYYY.MM.DD[.N]"
TAG=v$VER
[[ -f $KEY ]] || die "no signing key $KEY (tools/release.sh --init-key, or set WYSE_KIT_KEY)"
grep -qF "$(cut -d' ' -f2 "$KEY.pub")" "$SIGNERS" 2>/dev/null \
  || die "$SIGNERS does not contain $KEY.pub: boxes would refuse this release"
if [[ -z $DRY ]]; then
  [[ -z $(git status --porcelain) ]] || die "uncommitted changes: commit first"
  git fetch -q origin
  [[ $(git rev-parse HEAD) == $(git rev-parse '@{u}' 2>/dev/null) ]] || die "HEAD is not pushed to its upstream"
  ! gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1 || die "$TAG already exists: bump SETUP_VERSION"
fi

out=${DRY:-$(mktemp -d)}
mkdir -p "$out"
git archive --format=tar --prefix=wyse-setup/ HEAD | gzip -n >"$out/wyse-kit.tar.gz"
rm -f "$out/wyse-kit.tar.gz.sig"
ssh-keygen -Y sign -q -f "$KEY" -n wyse-kit "$out/wyse-kit.tar.gz"
ssh-keygen -Y verify -f "$SIGNERS" -I wyse-kit -n wyse-kit -s "$out/wyse-kit.tar.gz.sig" <"$out/wyse-kit.tar.gz" >/dev/null \
  || die "the new signature does not verify against $SIGNERS"
echo "Built and signed $TAG: $(du -h "$out/wyse-kit.tar.gz" | cut -f1) in $out"
[[ -n $DRY ]] && exit 0

gh release create "$TAG" --repo "$REPO" --target "$(git rev-parse HEAD)" --title "Setup kit $VER" \
  --notes "Install on a box (when no session is running): \`sudo wyse-doctor --update\`. Signed bundle; boxes verify it against /etc/wyse/kit-signers." \
  "$out/wyse-kit.tar.gz" "$out/wyse-kit.tar.gz.sig"
rm -rf "$out"
echo "Published $TAG. Boxes see it within 12 hours in wyse-doctor; install with: sudo wyse-doctor --update"
