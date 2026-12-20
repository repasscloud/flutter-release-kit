#!/usr/bin/env bash
# Builds, signs and notarises the frk command as a standalone macOS binary.
#
#   tool/release-macos-binary.sh [--dry-run] [--identity <name>] [--notary-profile <name>] [--out <dir>]
#
# Steps: compile with `dart compile exe`, sign with a Developer ID Application
# certificate and the hardened runtime, check the signature, run the binary,
# zip it with a SHA-256 file, notarise the zip with notarytool, then check that
# Gatekeeper accepts a quarantined copy.
#
# --dry-run stops after the zip: nothing is sent to Apple.
#
# The binary is built for this Mac's CPU (arm64 or x86_64). Notary credentials
# stay in the keychain profile made by `xcrun notarytool store-credentials`;
# they are never read, printed or passed on a command line here.
#
# Environment: FRK_SIGN_IDENTITY, FRK_NOTARY_PROFILE (the flags win).
# See CONTRIBUTING.md, "macOS binary".
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
entitlements="$root/tool/macos/frk.entitlements"
identity=${FRK_SIGN_IDENTITY:-Developer ID Application}
profile=${FRK_NOTARY_PROFILE:-repasscloud-notary}
out="$root/build/macos-binary"
dry_run=false

fail() { echo "error: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; }

while (($#)); do
  case $1 in
    --dry-run) dry_run=true ;;
    --identity) [[ $# -ge 2 ]] || fail "--identity needs a value"; identity=$2; shift ;;
    --notary-profile) [[ $# -ge 2 ]] || fail "--notary-profile needs a value"; profile=$2; shift ;;
    --out) [[ $# -ge 2 ]] || fail "--out needs a value"; out=$2; shift ;;
    -h|--help) usage; exit 0 ;;
    *) fail "unknown option: $1 (see --help)" ;;
  esac
  shift
done

[[ $(uname -s) == Darwin ]] || fail "this script runs on macOS only"
for tool in dart codesign xcrun ditto shasum plutil security; do
  command -v "$tool" >/dev/null || fail "$tool is not on PATH"
done
[[ -f $entitlements ]] || fail "missing $entitlements"

version=$(sed -n "s/^const packageVersion = '\(.*\)';$/\1/p" "$root/lib/src/links.dart")
[[ -n $version ]] || fail "could not read packageVersion from lib/src/links.dart"
case $(uname -m) in
  arm64) arch=arm64 ;;
  x86_64) arch=x64 ;;
  *) fail "unsupported CPU: $(uname -m)" ;;
esac
name="frk-$version-macos-$arch"

# One matching, valid signing identity, or codesign fails with an unclear error.
matches=$(security find-identity -v -p codesigning | grep -cF -e "\"$identity" -e ") $identity " || true)
((matches > 0)) || fail "no valid signing identity matches \"$identity\" (security find-identity -v -p codesigning)"
((matches == 1)) || fail "$matches identities match \"$identity\"; pass the full name or SHA-1 with --identity"

stage="$out/$name"
rm -rf "$stage" "$out/$name.zip" "$out/$name.zip.sha256"
mkdir -p "$stage"
bin="$stage/frk"

step "Compiling frk $version for macOS $arch"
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
team=$(sed -n 's/^TeamIdentifier=//p' <<<"$info")
ents=$(codesign -d --entitlements - --xml "$bin" 2>/dev/null)
grep -q 'com.apple.security.cs.allow-unsigned-executable-memory' <<<"$ents" ||
  fail "the allow-unsigned-executable-memory entitlement is missing"
echo "Signed by $(sed -n 's/^Authority=//p' <<<"$info" | head -1), team $team"

step "Running the signed binary"
got=$("$bin" --version) || fail "the signed binary did not run (exit $?)"
[[ $got == "frk $version" ]] || fail "expected \"frk $version\", got \"$got\""
"$bin" --help >/dev/null || fail "frk --help failed"
echo "$got"

step "Packaging"
(cd "$out" && ditto -c -k --keepParent "$name" "$name.zip" && shasum -a 256 "$name.zip" >"$name.zip.sha256")
cat "$out/$name.zip.sha256"

if $dry_run; then
  step "Dry run: not notarised"
  echo "Built $out/$name.zip"
  exit 0
fi

step "Notarising with keychain profile \"$profile\" (uploads the zip to Apple)"
result=$(xcrun notarytool submit "$out/$name.zip" --keychain-profile "$profile" --wait --output-format json) || true
id=$(plutil -extract id raw - <<<"$result" 2>/dev/null || true)
status=$(plutil -extract status raw - <<<"$result" 2>/dev/null || true)
echo "Submission ${id:-?}: ${status:-no status}"
if [[ $status != Accepted ]]; then
  [[ -z $id ]] || xcrun notarytool log "$id" --keychain-profile "$profile" >&2 || true
  fail "notarisation did not succeed"
fi

step "Checking Gatekeeper accepts a quarantined download"
check=$(mktemp -d)
trap 'rm -rf "$check"' EXIT
ditto -x -k "$out/$name.zip" "$check"
copy="$check/$name/frk"
xattr -w com.apple.quarantine "0081;$(printf '%x' "$(date +%s)");Safari;" "$copy"
# A bare command-line tool isn't an app bundle, so assess it as an install.
assess=$(spctl --assess --type install --verbose=4 "$copy" 2>&1) || fail "Gatekeeper rejected it: $assess"
grep -q 'source=Notarized Developer ID' <<<"$assess" || fail "Gatekeeper did not see a notarisation ticket: $assess"
echo "$assess"
[[ $("$copy" --version) == "frk $version" ]] || fail "the quarantined copy did not run"

step "Done"
echo "Notarised: $out/$name.zip"
echo "SHA-256:   $(cut -d' ' -f1 "$out/$name.zip.sha256")"
