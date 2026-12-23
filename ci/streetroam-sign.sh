#!/bin/bash
set -euo pipefail
umask 077
bundle=dev.streetroam.walk
export DISTRIBUTION_MODE=${1:-internal}
[[ "${RELEASE_VERSION:-}" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]
case "$DISTRIBUTION_MODE" in
  internal)
    swift_flags='OTHER_SWIFT_FLAGS=$(inherited) -D STREETROAM_TEST_LOGS'
    ;;
  app-store)
    swift_flags='OTHER_SWIFT_FLAGS=$(inherited)'
    ;;
  *) exit 1 ;;
esac
[[ "$BUILD" =~ ^[1-9][0-9]{0,3}$ && "$TEAM" =~ ^[A-Z0-9]{10}$ ]]
[[ "$PROFILE_UUID" =~ ^[a-fA-F0-9-]{36}$ && "$CERT_SHA256" =~ ^[a-fA-F0-9]{64}$ ]]
[[ -n "$P12_B64" && -n "$P12_PASSWORD" ]]

work=$(mktemp -d "$RUNNER_TEMP/sign.XXXXXX")
kc="$work/signing.keychain-db"
profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
installed=
cleanup() {
  if [[ -n "$installed" ]]; then rm -f "$installed"; fi
  security delete-keychain "$kc" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT
printf '%s' "$P12_B64" | base64 -D > "$work/dist.p12"
# Prefer the live profile from App Store Connect (Apple regenerates it, with a new UUID,
# whenever the App ID gains a capability); fall back to the stored secret.
if [[ -n "${UPLOAD_KEY:-}" ]] && node ci/streetroam-fetch-profile.mjs "$work/profile"; then
  :
else
  [[ -n "${PROFILE_B64:-}" ]]
  printf '%s' "$PROFILE_B64" | base64 -D > "$work/profile"
fi
unset P12_B64 PROFILE_B64 UPLOAD_KEY
pass=$(openssl rand -hex 32)
security create-keychain -p "$pass" "$kc"
security set-keychain-settings -lut 1800 "$kc"
security unlock-keychain -p "$pass" "$kc"
security import "$work/dist.p12" -k "$kc" -P "$P12_PASSWORD" -T /usr/bin/codesign >/dev/null
unset P12_PASSWORD
rm "$work/dist.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" "$kc" >/dev/null
unset pass
security list-keychains -d user -s "$kc"
security find-identity -v -p codesigning "$kc" > "$work/identities"
# The certificate carries the developer's own name, which xcodebuild prints: GitHub blanks it in the log from here on.
sed -n 's/.*"[^":]*: \(.*\) ([A-Z0-9]*)".*/\1/p' "$work/identities" | sort -u | while IFS= read -r holder; do
  if [[ -n "$holder" ]]; then echo "::add-mask::$holder"; fi
done
security find-certificate -a -c 'Apple Root CA' -p /System/Library/Keychains/SystemRootCertificates.keychain > "$work/apple-roots.pem"
openssl smime -verify -inform DER -in "$work/profile" -CAfile "$work/apple-roots.pem" \
  -purpose any -out "$work/profile.plist"
python3 ci/streetroam-verify.py profile "$work"
fingerprint=$(cat "$work/identity")
mkdir -p "$profiles"
target="$profiles/$PROFILE_UUID.mobileprovision"
[[ ! -e "$target" ]]
installed="$target"
cp "$work/profile" "$installed"

xcodebuild -help > "$work/xcode-help" 2>&1
grep -q 'testFlightInternalTestingOnly' "$work/xcode-help"
sdk=$(xcrun --sdk iphoneos --show-sdk-version)
(( ${sdk%%.*} >= 26 ))
xcodebuild -project StreetRoam.xcodeproj -scheme StreetRoam -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$work/StreetRoam.xcarchive" \
  "$swift_flags" MARKETING_VERSION="$RELEASE_VERSION" \
  DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$fingerprint" \
  STREETROAM_PROFILE_SPECIFIER="$PROFILE_UUID" CURRENT_PROJECT_VERSION="$BUILD" archive
xcodebuild -exportArchive -archivePath "$work/StreetRoam.xcarchive" \
  -exportPath "$work/export" -exportOptionsPlist "$work/options.plist"
ipa="$work/export/StreetRoam.ipa"
ditto -x -k "$ipa" "$work/unpacked"
app="$work/unpacked/Payload/StreetRoam.app"
codesign --verify --deep --strict -R='anchor apple generic' "$app"
(cd "$work" && codesign -d --extract-certificates "$app")
cmp "$work/codesign0" "$work/leaf.der"
cmp "$app/embedded.mobileprovision" "$work/profile"
codesign -d --entitlements - --xml "$app" | /usr/bin/plutil -convert xml1 -o - - > "$work/signed-entitlements.plist"
python3 ci/streetroam-verify.py package "$work"
cp "$ipa" "$RUNNER_TEMP/StreetRoam.ipa"
digest=$(shasum -a 256 "$ipa" | cut -d' ' -f1)
echo "Verified signed $DISTRIBUTION_MODE IPA SHA-256 $digest"
echo "sha256=$digest" >> "$GITHUB_OUTPUT"
