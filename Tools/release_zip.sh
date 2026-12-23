#!/bin/zsh
# Makes the direct download: a universal FuzzyBar.app signed with Developer ID
# and notarized, zipped as build/FuzzyBar-<version>.zip. Gatekeeper opens it on
# any Mac without the App Store.
#
#   Tools/release_zip.sh              # build, sign, notarize, staple, zip
#   Tools/release_zip.sh --upload     # the same, then attach it to the
#                                     # GitHub release tagged v<version>
#
# Signing: SIGN_IDENTITY, by default the keychain's "Developer ID Application"
# certificate. An App Store or development certificate will not do: notarization
# refuses them.
#
# Notary credentials, one of:
#   NOTARY_PROFILE    a keychain profile made once with
#                     `xcrun notarytool store-credentials`
#   NOTARY_KEY, NOTARY_KEY_ID, NOTARY_ISSUER
#                     an App Store Connect API key file, its ID and issuer
# Neither is kept in the repository.
set -euo pipefail
cd "$(dirname "$0")/.."

UPLOAD=0
[[ "${1:-}" == "--upload" ]] && UPLOAD=1

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    NOTARY_AUTH=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n "${NOTARY_KEY:-}" && -n "${NOTARY_KEY_ID:-}" && -n "${NOTARY_ISSUER:-}" ]]; then
    NOTARY_AUTH=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
else
    echo "Set NOTARY_PROFILE, or NOTARY_KEY with NOTARY_KEY_ID and NOTARY_ISSUER." >&2
    exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
TAG="v$VERSION"
# A download named for a version must be that version's source, so an upload
# is only made from the tagged commit with nothing changed on top.
if (( UPLOAD )); then
    [[ "$(git rev-parse HEAD)" == "$(git rev-parse "$TAG^{commit}" 2>/dev/null)" ]] \
        || { echo "HEAD is not $TAG; check out the tag to upload its build." >&2; exit 1; }
    # Untracked files count: SwiftPM compiles any source it finds in the tree.
    [[ -z "$(git status --porcelain)" ]] \
        || { echo "The checkout has uncommitted or untracked files." >&2; exit 1; }
fi

SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application}" ARCHS="arm64 x86_64" ./build.sh

APP="build/FuzzyBar.app"
ZIP="build/FuzzyBar-$VERSION.zip"
BINARY_ARCHS="$(lipo -archs "$APP/Contents/MacOS/FuzzyBar")"
[[ "$BINARY_ARCHS" == *arm64* && "$BINARY_ARCHS" == *x86_64* ]] \
    || { echo "Expected a universal binary, got: $BINARY_ARCHS" >&2; exit 1; }

# The notary service takes an archive, but the ticket is stapled to the app,
# so the zip is made twice: once to submit, once to ship with the ticket in.
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" "${NOTARY_AUTH[@]}" --wait
xcrun stapler staple "$APP"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

# What a downloader's Mac will decide, asked of the shipped copy rather than
# the one in build/.
CHECK="$(mktemp -d)"
trap 'rm -rf "$CHECK"' EXIT
ditto -x -k "$ZIP" "$CHECK"
spctl --assess --type execute --verbose=2 "$CHECK/FuzzyBar.app"
xcrun stapler validate "$CHECK/FuzzyBar.app"

echo "Made $ZIP ($BINARY_ARCHS)"
shasum -a 256 "$ZIP"

if (( UPLOAD )); then
    gh release upload "$TAG" "$ZIP" --clobber
    echo "Attached to release $TAG"
fi
