#!/bin/zsh
# Builds a release Nokren.app (universal), with the nokren CLI and the Agent Skill inside, signs it
# inside-out, verifies it and zips it. Notarizes only when asked. Uploads nothing else.
#
#   scripts/release/build.sh
#
# Environment (all optional):
#   NOKREN_SIGN_IDENTITY   "Developer ID Application: Name (TEAMID)". Without it every binary is signed
#                          ad hoc: fine on this Mac, blocked by Gatekeeper anywhere else.
#   NOKREN_NOTARY_PROFILE  notarytool keychain profile (xcrun notarytool store-credentials). Submits the
#                          zip to Apple's notary service and staples the ticket. Needs NOKREN_SIGN_IDENTITY.
#   NOKREN_SUPPORT_URL     replaces the https support page set in project.yml. Set but empty: no support action anywhere.
#   NOKREN_ARCHS           default "arm64 x86_64".
#   NOKREN_RELEASE_DIR     where everything is written, default build/release. A build anywhere else also leaves no
#                          LaunchServices or Share menu registration behind.
#   NOKREN_REPLACE_IN_USE  1 replaces a Nokren.app that browsers on this Mac use or that is running; without it the
#                          build stops before touching it.
#
# Output there: Nokren.app, Nokren-<version>.zip, .dmg and .sha256, BUILD_INFO.txt, nokren.dSYM (the app's and the
# browser host's dSYMs are in DerivedData)
set -euo pipefail
repo=${0:A:h:h:h}
cd "$repo"

archs=${NOKREN_ARCHS:-"arm64 x86_64"}
identity=${NOKREN_SIGN_IDENTITY:-}
notary=${NOKREN_NOTARY_PROFILE:-}
support_setting=()
(( $+NOKREN_SUPPORT_URL )) && support_setting=("NOKREN_SUPPORT_URL=$NOKREN_SUPPORT_URL")
out=${${NOKREN_RELEASE_DIR:-build/release}:a}
derived=$out/DerivedData

if [[ -n $notary && -z $identity ]]; then
  echo "NOKREN_NOTARY_PROFILE needs NOKREN_SIGN_IDENTITY: Apple notarizes only Developer ID signatures." >&2
  exit 2
fi
if [[ -n ${NOKREN_SUPPORT_URL:-} && ! $NOKREN_SUPPORT_URL =~ '^https://[^/?#@[:space:]]+([/?#][^[:space:]]*)?$' ]]; then
  echo "NOKREN_SUPPORT_URL must be an https URL without a user name or spaces." >&2
  exit 2
fi

# Browsers start the helper inside this very app: an ad hoc rebuild changes its cdhash and breaks the extension.
in_use=()
for manifest in ~/Library/Application\ Support/{*,*/*}/NativeMessagingHosts/app.nokren.browser.json(N); do
  [[ $(plutil -extract path raw "$manifest" 2>/dev/null) == "$out/Nokren.app/"* ]] && in_use+=("$manifest")
done
pgrep -qf "^$out/Nokren.app/Contents/" && in_use+=("a running copy")
if (( $#in_use )) && [[ ${NOKREN_REPLACE_IN_USE:-} != 1 ]]; then
  print -u2 "$out/Nokren.app is in use:"
  print -u2 -l "  "$^in_use
  print -u2 "Build elsewhere with NOKREN_RELEASE_DIR=DIR, or set NOKREN_REPLACE_IN_USE=1 to replace it."
  exit 3
fi

dirty=$(git status --porcelain --untracked-files=no | wc -l | tr -d ' ')
[[ $dirty == 0 ]] || echo "warning: $dirty tracked files differ from $(git rev-parse --short HEAD); the build records it" >&2

scripts/release/notices.sh --check

rm -rf "$out/Nokren.app" "$out/nokren.dSYM" "$out"/Nokren-*.zip(N) "$out"/Nokren-*.dmg(N) "$out"/Nokren-*.sha256(N)
mkdir -p "$out"

stage=$(mktemp -d "${TMPDIR:-/tmp}/nokren-dmg.XXXXXX")
cleanup() {
  rm -rf "${stage:?}"
  [[ $out == "$repo/build/release" ]] && return
  # xcodebuild registers what it builds, under the identifiers of the person's own Nokren.
  local lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister copy
  for copy in "$derived/Build/Products/Release/Nokren.app" "$out/Nokren.app"; do
    pluginkit -r "$copy/Contents/PlugIns/NokrenShare.appex" 2>/dev/null || true
    $lsregister -u "$copy" 2>/dev/null || true
  done
}
trap cleanup EXIT

echo "==> app (Release, $archs)"
xcodegen generate --quiet
# Signing happens below, inside-out, so the embedded CLI and skill are sealed by the app's signature.
# DEPLOYMENT_POSTPROCESSING strips the symbol tables (half of each binary); the dSYMs stay in $derived.
xcodebuild -project Nokren.xcodeproj -scheme Nokren -configuration Release -derivedDataPath "$derived" \
  ARCHS="$archs" ONLY_ACTIVE_ARCH=NO $support_setting DEPLOYMENT_POSTPROCESSING=YES \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO build -quiet
ditto "$derived/Build/Products/Release/Nokren.app" "$out/Nokren.app"
app=$out/Nokren.app

echo "==> nokren CLI (release, $archs)"
arch_flags=()
for arch in ${(z)archs}; do arch_flags+=(--arch $arch); done
swift build -c release ${arch_flags[@]} --product nokren
cli_bin=$(swift build -c release ${arch_flags[@]} --show-bin-path)
ditto "$cli_bin/nokren" "$app/Contents/Helpers/nokren"
ditto "$cli_bin/nokren.dSYM" "$out/nokren.dSYM"
strip -x "$app/Contents/Helpers/nokren"

echo "==> Agent Skill"
ditto skills/nokren "$app/Contents/Resources/skills/nokren"
ditto LICENSE "$app/Contents/Resources/LICENSE.txt"

echo "==> signing (${identity:-ad hoc})"
sign=(codesign --force --options runtime --sign "${identity:--}")
[[ -n $identity ]] && sign+=(--timestamp)
# Helpers first: their identifiers are what the app's peer check and users' allow-lists name.
"${sign[@]}" --identifier app.nokren.browser-host "$app/Contents/Helpers/nokren-browser-host"
"${sign[@]}" --identifier app.nokren.cli "$app/Contents/Helpers/nokren"
# With its entitlements: re-signing without them drops the sandbox, and macOS loads no unsandboxed share extension.
"${sign[@]}" --entitlements ShareExtension/NokrenShare.entitlements "$app/Contents/PlugIns/NokrenShare.appex"
"${sign[@]}" "$app"

support=$(/usr/libexec/PlistBuddy -c "Print :NokrenSupportURL" "$app/Contents/Info.plist")
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")
build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$app/Contents/Info.plist")
zip=$out/Nokren-$version.zip

{
  echo "version: $version ($build)"
  echo "commit: $(git rev-parse HEAD)$([[ $dirty == 0 ]] || echo " + $dirty modified files")"
  echo "built: $(date -u +%Y-%m-%dT%H:%M:%SZ) with $(xcodebuild -version | head -1), $(swift --version 2>&1 | head -1)"
  echo "archs: $archs"
  echo "signature: ${identity:-ad hoc (not distributable)}"
  echo "support url: ${support:-none}"
} > "$out/BUILD_INFO.txt"

scripts/release/verify.sh "$app"

ditto -c -k --keepParent "$app" "$zip"
if [[ -n $notary ]]; then
  echo "==> notarizing (uploads $zip to Apple)"
  xcrun notarytool submit "$zip" --keychain-profile "$notary" --wait
  xcrun stapler staple "$app"
  rm "$zip"
  ditto -c -k --keepParent "$app" "$zip"
  echo "notarization: stapled" >> "$out/BUILD_INFO.txt"
  scripts/release/verify.sh --distribution "$app"
else
  echo "notarization: not done" >> "$out/BUILD_INFO.txt"
  echo "Not notarized (NOKREN_NOTARY_PROFILE unset): Gatekeeper will refuse this build on other Macs."
fi
# The disk image people download: the (stapled) app and a link to Applications to drag it onto.
dmg=$out/Nokren-$version.dmg
ditto "$app" "$stage/Nokren.app"
ln -s /Applications "$stage/Applications"
rm -f "$dmg"
hdiutil create -quiet -volname "Nokren $version" -srcfolder "$stage" -fs APFS -format ULFO "$dmg"
hdiutil verify -quiet "$dmg"
if [[ -n $identity ]]; then
  codesign --sign "$identity" --timestamp "$dmg"
fi
if [[ -n $notary ]]; then
  echo "==> notarizing (uploads $dmg to Apple)"
  xcrun notarytool submit "$dmg" --keychain-profile "$notary" --wait
  xcrun stapler staple "$dmg"
fi
echo "dmg: $(basename "$dmg"), $(du -h "$dmg" | cut -f1)" >> "$out/BUILD_INFO.txt"
# What a GitHub release lists next to the downloads, and what the Homebrew cask pins (scripts/release/cask.sh).
(cd "$out" && shasum -a 256 "${zip:t}" "${dmg:t}" > "Nokren-$version.sha256")

echo "==> $zip"
echo "==> $dmg"
echo "==> $out/Nokren-$version.sha256"
cat "$out/BUILD_INFO.txt"
