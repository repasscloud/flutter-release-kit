#!/usr/bin/env bash
# Builds frk with frk's own source, then signs and notarises it for macOS:
# a standalone binary, a tarball and a DMG, ready to distribute.
#
#   tool/release-macos-binary.sh [--dry-run] [--identity <name>] [--notary-profile <name>]
#
# Writes dist/frk-<version>-aarch64-apple-darwin/:
#   frk                                         the signed, notarised binary
#   frk-<version>-aarch64-apple-darwin.tar.gz   the binary alone (for Homebrew and downloads)
#   frk-<version>-aarch64-apple-darwin.dmg      a laid-out DMG: drag frk to bin; stapled
#   SHA256SUMS                                  checksums of all three
#
# Steps: compile with `dart compile exe`; sign with a Developer ID Application
# certificate and the hardened runtime; check the signature; run the new frk,
# which reports the version every file is named after; build the tarball and
# the DMG; sign the DMG; notarise it (Apple's ticket covers the binary inside,
# and so the same binary in the tarball); staple the DMG; check Gatekeeper
# accepts the DMG and a quarantined copy of the binary from the tarball; write
# SHA256SUMS.
#
# --dry-run builds and signs everything but sends nothing to Apple: no
# notarisation, no stapling, no Gatekeeper checks.
#
# frk ships for Apple silicon only, so run this on an Apple silicon Mac (Dart
# can't cross-compile for Intel Macs). Notary credentials stay in the keychain
# profile made by `xcrun notarytool store-credentials`; they are never read,
# printed or passed on a command line here.
#
# Environment: FRK_SIGN_IDENTITY, FRK_NOTARY_PROFILE (the flags win), and
# FRK_PYTHON: a Python 3.11 or newer for the DMG tools (otherwise the first
# such python3 / python3.1x on PATH).
# See CONTRIBUTING.md, "macOS binary".
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
macos="$root/tool/macos"
entitlements="$macos/frk.entitlements"
identity=${FRK_SIGN_IDENTITY:-Developer ID Application}
profile=${FRK_NOTARY_PROFILE:-repasscloud-notary}
dry_run=false

fail() { echo "error: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }
usage() { sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; }

while (($#)); do
  case $1 in
    --dry-run) dry_run=true ;;
    --identity) [[ $# -ge 2 ]] || fail "--identity needs a value"; identity=$2; shift ;;
    --notary-profile) [[ $# -ge 2 ]] || fail "--notary-profile needs a value"; profile=$2; shift ;;
    -h|--help) usage; exit 0 ;;
    *) fail "unknown option: $1 (see --help)" ;;
  esac
  shift
done

# ---------------------------------------------------------------- preflight
[[ $(uname -s) == Darwin ]] || fail "this script runs on macOS only"
for tool in dart codesign xcrun tar shasum plutil security iconutil tiffutil diskutil; do
  command -v "$tool" >/dev/null || fail "$tool is not on PATH"
done
[[ -f $entitlements ]] || fail "missing $entitlements"

# Apple silicon only: dart compile exe builds for this Mac's CPU and can't
# target Intel Macs.
case $(uname -m) in
  arm64) triple=aarch64-apple-darwin ;;
  x86_64) fail "frk's macOS binary is for Apple silicon only; run this on an Apple silicon Mac. Intel Macs install frk with: dart pub global activate flutter_release_kit" ;;
  *) fail "unsupported CPU: $(uname -m)" ;;
esac

# The DMG tools (tool/macos/dmg/requirements.txt) need Python 3.11 or newer.
# Apple's /usr/bin/python3 is older, so look further, and check before building.
python_ok() { "$1" -c 'import sys; sys.exit(sys.version_info < (3, 11))' >/dev/null 2>&1; }
python=""
if [[ -n ${FRK_PYTHON:-} ]]; then
  python_ok "$FRK_PYTHON" || fail "FRK_PYTHON ($FRK_PYTHON) is not Python 3.11 or newer"
  python=$FRK_PYTHON
else
  for candidate in python3 python3.15 python3.14 python3.13 python3.12 python3.11; do
    if command -v "$candidate" >/dev/null && python_ok "$candidate"; then
      python=$(command -v "$candidate")
      break
    fi
  done
  [[ -n $python ]] || fail "the DMG tools need Python 3.11 or newer (brew install python), or set FRK_PYTHON"
fi

# One matching, valid signing identity (by name or SHA-1), or codesign fails unclearly.
matches=$(security find-identity -v -p codesigning | grep -cF -e "\"$identity" -e ") $identity " || true)
((matches > 0)) || fail "no valid signing identity matches \"$identity\" (security find-identity -v -p codesigning)"
((matches == 1)) || fail "$matches identities match \"$identity\"; pass the full name or SHA-1 with --identity"

if ! $dry_run; then
  # Fail now, not after the build, if the profile is missing or its key is revoked.
  xcrun notarytool history --keychain-profile "$profile" >/dev/null 2>&1 ||
    fail "notarytool can't use keychain profile \"$profile\". Make it with: xcrun notarytool store-credentials \"$profile\""
fi

work="$root/build/macos-binary"
venv="$root/build/dmg-venv"
rm -rf "$work"
mkdir -p "$work"
tmp=$(mktemp -d)
mounted=""
cleanup() {
  [[ -z $mounted ]] || diskutil eject "$mounted" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT
bin="$work/frk"

# ------------------------------------------------------- build frk with frk
step "Compiling frk from $(git -C "$root" rev-parse --short HEAD 2>/dev/null || echo 'this checkout') for $triple"
(cd "$root" && dart pub get >/dev/null && dart compile exe bin/frk.dart -o "$bin")

step "Signing with \"$identity\" (hardened runtime)"
codesign --force --timestamp --options runtime \
  --entitlements "$entitlements" --sign "$identity" "$bin"

step "Checking the signature"
codesign --verify --strict --verbose=2 "$bin"
info=$(codesign -dvv "$bin" 2>&1)
grep -q 'flags=.*runtime' <<<"$info" || fail "the hardened runtime is not enabled"
grep -q '^Authority=Developer ID Application' <<<"$info" || fail "not signed with a Developer ID Application certificate"
grep -q '^Timestamp=' <<<"$info" || fail "the signature has no secure timestamp"
ents=$(codesign -d --entitlements - --xml "$bin" 2>/dev/null)
grep -q 'com.apple.security.cs.allow-unsigned-executable-memory' <<<"$ents" ||
  fail "the allow-unsigned-executable-memory entitlement is missing"
signer=$(sed -n 's/^Authority=//p' <<<"$info" | head -1)
echo "Signed by $signer"

step "Asking the new frk for its version"
reported=$("$bin" --version) || fail "the signed frk did not run"
version=${reported#frk }
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "frk --version printed \"$reported\""
pubspec=$(sed -nE 's/^version: *([0-9.]+).*/\1/p' "$root/pubspec.yaml")
[[ $version == "$pubspec" ]] || fail "frk reports $version but pubspec.yaml says $pubspec"
"$bin" --help >/dev/null || fail "frk --help failed"
echo "frk $version"

name="frk-$version-$triple"
tarball="$work/$name.tar.gz"
dmg="$work/$name.dmg"

# ----------------------------------------------------------------- tarball
step "Packing the binary into a tarball"
# frk alone at the top (Homebrew installs it from there), owned by root, and
# no AppleDouble files, extended attributes or ACLs: the signature is inside
# the binary.
COPYFILE_DISABLE=1 tar --no-mac-metadata --no-xattrs --no-acls --uid 0 --gid 0 \
  -czf "$tarball" -C "$work" frk
[[ $(tar -tzf "$tarball") == frk ]] || fail "the tarball should hold only frk"

# --------------------------------------------------------------------- DMG
step "Building the DMG"
if ! cmp -s "$macos/dmg/requirements.txt" "$venv/requirements.txt" 2>/dev/null ||
  ! python_ok "$venv/bin/python"; then
  echo "Installing dmgbuild into ${venv#"$root/"} ($("$python" -V))"
  rm -rf "$venv"
  "$python" -m venv "$venv"
  "$venv/bin/pip" install --quiet --disable-pip-version-check -r "$macos/dmg/requirements.txt"
  cp "$macos/dmg/requirements.txt" "$venv/requirements.txt"
fi
"$venv/bin/python" -I "$macos/dmg/background.py" "$tmp" "$version"
# One TIFF with both sizes: Finder picks the sharp one on Retina screens.
tiffutil -cathidpicheck "$tmp/background.png" "$tmp/background@2x.png" -out "$tmp/background.tiff" 2>/dev/null
"$venv/bin/python" -I "$macos/dmg/volume_icon.py" "$tmp/frk.iconset"
iconutil -c icns "$tmp/frk.iconset" -o "$tmp/frk.icns"
"$venv/bin/dmgbuild" -s "$macos/dmg/settings.py" \
  -D binary="$bin" -D background="$tmp/background.tiff" -D icon="$tmp/frk.icns" \
  "frk $version" "$dmg" >/dev/null

step "Signing the DMG"
codesign --force --timestamp --sign "$identity" "$dmg"
codesign --verify --strict "$dmg"

if $dry_run; then
  echo
  echo "Dry run: nothing sent to Apple, so nothing is notarised."
else
  # ------------------------------------------------------------ notarise
  step "Notarising the DMG with keychain profile \"$profile\" (uploads it to Apple and waits)"
  result=$(xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait --output-format json) || true
  id=$(plutil -extract id raw - <<<"$result" 2>/dev/null || true)
  status=$(plutil -extract status raw - <<<"$result" 2>/dev/null || true)
  echo "Submission ${id:-?}: ${status:-no status}"
  if [[ $status != Accepted ]]; then
    [[ -z $id ]] || xcrun notarytool log "$id" --keychain-profile "$profile" >&2 || true
    fail "notarisation did not succeed; nothing is ready to share"
  fi

  step "Stapling the ticket to the DMG"
  xcrun stapler staple -q "$dmg"
  xcrun stapler validate -q "$dmg"

  # ---------------------------------------------------------- Gatekeeper
  step "Checking Gatekeeper"
  quarantine="0081;$(printf '%x' "$(date +%s)");Safari;"

  check=$(spctl --assess --type open --context context:primary-signature --verbose=4 "$dmg" 2>&1) ||
    fail "Gatekeeper rejects the DMG: $check"
  grep -q 'source=Notarized Developer ID' <<<"$check" || fail "the DMG isn't notarised: $check"
  echo "DMG: accepted, Notarized Developer ID"

  mkdir "$tmp/unpacked"
  tar -xzf "$tarball" -C "$tmp/unpacked"
  copy="$tmp/unpacked/frk"
  xattr -w com.apple.quarantine "$quarantine" "$copy"
  # A command-line tool isn't an app bundle: assess it as an install.
  check=$(spctl --assess --type install --verbose=4 "$copy" 2>&1) ||
    fail "Gatekeeper rejects the binary from the tarball: $check"
  grep -q 'source=Notarized Developer ID' <<<"$check" || fail "the binary from the tarball isn't notarised: $check"
  [[ $("$copy" --version) == "frk $version" ]] || fail "a quarantined copy of the binary from the tarball did not run"
  echo "Binary from the tarball (quarantined copy): accepted, Notarized Developer ID, runs"

  # Prints "<dev>\t<hint>\t<mount point>"; the mount point may hold spaces.
  # Single-hyphen options: older macOS (Ventura) rejects the -- spellings.
  mounted=$(diskutil image attach -nobrowse -readOnly "$dmg" | awk -F'\t' '$NF ~ /^\/Volumes\// {print $NF; exit}')
  [[ -d $mounted ]] || fail "could not mount the DMG"
  [[ $("$mounted/frk" --version) == "frk $version" ]] || fail "frk in the DMG did not run"
  [[ $(readlink "$mounted/bin") == /usr/local/bin ]] || fail "the DMG's bin link is wrong"
  diskutil eject "$mounted" >/dev/null
  mounted=""
  echo "DMG contents: frk runs, bin -> /usr/local/bin"
fi

# ------------------------------------------------------------------ output
step "Writing the output folder"
out="$root/dist/$name"
rm -rf "$out"
mkdir -p "$out"
cp -p "$bin" "$out/frk"
mv "$tarball" "$dmg" "$out/"
(cd "$out" && shasum -a 256 frk "$name.tar.gz" "$name.dmg" >SHA256SUMS)
codesign --verify --strict "$out/frk"

echo
if $dry_run; then
  echo "Built (dry run, NOT notarised; don't distribute): ${out#"$root/"}/"
else
  echo "Ready to distribute: ${out#"$root/"}/"
fi
ls -lh "$out" | tail -n +2
cat "$out/SHA256SUMS"
