#!/bin/zsh
# Checks a built Nokren.app before it is shipped. Prints PASS, FAIL or BLOCKED per check; exits 1 on any
# FAIL. BLOCKED means the check needs something this build doesn't have (a Developer ID signature, a
# notarization ticket); it is never reported as a pass.
#
#   scripts/release/verify.sh [--distribution] path/to/Nokren.app
#
# --distribution turns BLOCKED signing and notarization checks into failures (for a Developer ID build).
set -uo pipefail
distribution=0
[[ ${1:-} == --distribution ]] && { distribution=1; shift; }
app=${1:?usage: verify.sh [--distribution] Nokren.app}
failures=0

pass() { print "PASS     $1"; }
fail() { print "FAIL     $1${2:+ — $2}"; failures=$((failures + 1)); }
blocked() {
  if (( distribution )); then fail "$1" "$2"; else print "BLOCKED  $1${2:+ — $2}"; fi
}

[[ -d $app/Contents ]] || { fail "bundle" "$app isn't an app bundle"; exit 1; }
plist=$app/Contents/Info.plist
info() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist" 2>/dev/null; }

# Everything executable that ships: the app, its helpers, the Share extension and any Mach-O in Frameworks.
share=$app/Contents/PlugIns/NokrenShare.appex
binaries=("$app/Contents/MacOS/Nokren" "$app/Contents/Helpers/nokren-browser-host" "$app/Contents/Helpers/nokren" "$share/Contents/MacOS/NokrenShare")
for file in "$app"/Contents/Frameworks/**/*(N.); do
  file -b "$file" | grep -q Mach-O && binaries+=("$file")
done

for binary in "${binaries[@]}"; do
  name=${binary#$app/}
  [[ -x $binary ]] || { fail "$name present" "missing"; continue; }
  archs=$(lipo -archs "$binary" 2>/dev/null)
  [[ $archs == *arm64* ]] && [[ $archs == *x86_64* ]] && pass "$name universal ($archs)" || fail "$name universal" "archs: $archs"
  details=$(codesign -dv --verbose=4 "$binary" 2>&1)
  [[ $details =~ 'flags=0x[0-9a-f]+\([^)]*runtime' ]] && pass "$name hardened runtime" || fail "$name hardened runtime" "no runtime flag"
  entitlements=$(codesign -d --entitlements - --xml "$binary" 2>/dev/null)
  # The Share extension's are compared below; nothing else has or needs any.
  if [[ $binary != $share/* ]]; then
    [[ -z $entitlements ]] && pass "$name has no entitlements" || fail "$name has no entitlements" "$entitlements"
  fi
  # Absolute build paths leak the builder's user name and layout into a public binary.
  foreign=$(otool -L "$binary" | sed -n 's/^\t\(.*\) (compat.*/\1/p' | grep -v -E '^(/System/Library/|/usr/lib/)' | sort -u)
  [[ -z $foreign ]] && pass "$name links only system libraries" || fail "$name links only system libraries" "${foreign//$'\n'/, }"
  minimum=$(vtool -show-build "$binary" | awk '$1 == "minos" { print $2 }' | sort -u | paste -sd, -)
  [[ $minimum == 26.0 ]] && pass "$name runs on macOS 26.0 and later" || fail "$name minimum macOS" "$minimum"
  # Debug builds read these from the environment to run without a window (scripts/qa).
  hooks=$(strings -a "$binary" | grep -E -c 'NOKREN_QA|NokrenQA')
  [[ $hooks == 0 ]] && pass "$name has no QA hooks" || fail "$name has no QA hooks" "$hooks strings"
  leaks=$(strings -a "$binary" | grep -E -c '/Users/[^/ ]+/|/DerivedData/|\.build/(debug|release|out)/')
  [[ $leaks == 0 ]] && pass "$name has no build paths" || fail "$name has no build paths" "$leaks strings name /Users/…, DerivedData or .build"
done

identifier() { codesign -dv "$1" 2>&1 | sed -n 's/^Identifier=//p'; }
[[ $(identifier "$app/Contents/Helpers/nokren-browser-host") == app.nokren.browser-host ]] \
  && pass "browser host identifier app.nokren.browser-host" || fail "browser host identifier" "$(identifier "$app/Contents/Helpers/nokren-browser-host")"
[[ $(identifier "$app/Contents/Helpers/nokren") == app.nokren.cli ]] && pass "CLI identifier app.nokren.cli" || fail "CLI identifier"
[[ $(identifier "$share") == app.nokren.Nokren.Share ]] && pass "Share extension identifier app.nokren.Nokren.Share" || fail "Share extension identifier" "$(identifier "$share")"
# The sandbox and read access to what is shared, nothing else: no network, no temporary exceptions, no app group.
share_entitlements=$(codesign -d --entitlements - --xml "$share" 2>/dev/null | plutil -convert json -o - - 2>/dev/null \
  | python3 -c 'import json, sys; print(json.dumps(json.load(sys.stdin), sort_keys=True))' 2>/dev/null)
[[ $share_entitlements == '{"com.apple.security.app-sandbox": true, "com.apple.security.files.user-selected.read-only": true}' ]] \
  && pass "Share extension sandboxed with read access to shared files only" || fail "Share extension entitlements" "$share_entitlements"

# macOS lists a service without the key turned off.
services=$(info NSServices | grep -c 'NSMessage = ')
[[ $services -gt 0 && $(info NSServices | grep -c 'NSRequiredContext = ') == $services ]] \
  && pass "$services Finder services on by default" || fail "Finder services on by default" "NSRequiredContext missing"

codesign --verify --deep --strict "$app" 2>/dev/null && pass "signature seals the bundle (codesign --verify --deep --strict)" \
  || fail "signature seals the bundle" "$(codesign --verify --deep --strict "$app" 2>&1 | tail -1)"

team=$(codesign -dv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
if [[ -z $team || $team == "not set" ]]; then
  blocked "Developer ID signature" "ad hoc; set NOKREN_SIGN_IDENTITY"
else
  authority=$(codesign -dv --verbose=4 "$app" 2>&1 | sed -n 's/^Authority=//p' | head -1)
  [[ $authority == "Developer ID Application:"* ]] && pass "Developer ID signature ($authority)" || fail "Developer ID signature" "$authority"
  for helper in Helpers/nokren-browser-host Helpers/nokren PlugIns/NokrenShare.appex; do
    helper_team=$(codesign -dv "$app/Contents/$helper" 2>&1 | sed -n 's/^TeamIdentifier=//p')
    [[ $helper_team == $team ]] && pass "$helper signed by team $team" || fail "$helper team" "$helper_team, app $team"
  done
fi

if xcrun stapler validate -q "$app" 2>/dev/null; then pass "notarization ticket stapled"; else blocked "notarization ticket stapled" "not notarized"; fi
assessment=$(spctl -a -vv -t exec "$app" 2>&1)
if [[ $assessment == *accepted* ]]; then pass "Gatekeeper accepts ($(print -r -- $assessment | sed -n 's/^source=//p'))"
else blocked "Gatekeeper accepts" "$(print -r -- $assessment | head -1)"; fi

version=$(info CFBundleShortVersionString)
[[ -n $version ]] && pass "version $version ($(info CFBundleVersion))" || fail "version" "CFBundleShortVersionString missing"
support=$(info NokrenSupportURL)
if [[ -z $support ]]; then pass "support URL empty: no support action in this build"
elif [[ $support =~ '^https://[^/?#@[:space:]]+([/?#][^[:space:]]*)?$' ]]; then pass "support URL $support"
else fail "support URL" "'$support' is neither empty nor an https URL without a user name"; fi

[[ -s $app/Contents/Resources/ThirdPartyNotices.txt ]] && pass "third-party notices bundled" || fail "third-party notices bundled" "Resources/ThirdPartyNotices.txt missing"
license=${0:A:h:h:h}/LICENSE
cmp -s "$license" "$app/Contents/Resources/LICENSE.txt" && pass "license bundled" || fail "license bundled" "Resources/LICENSE.txt isn't the repository's LICENSE"
# The languages of the string catalog, in the app and in the Share extension. English is the development region: the
# keys are its text, so it may have no folder.
languages=$(python3 -c 'import json, sys
strings = json.load(open(sys.argv[1]))["strings"].values()
print(*sorted({tag for entry in strings for tag in entry.get("localizations", {})} - {"en"}))' "${0:A:h:h:h}/App/Resources/Localizable.xcstrings")
for bundle in "$app" "$share"; do
  found=($bundle/Contents/Resources/*.lproj/Localizable.strings(N:h:t:r))
  missing=(${${=languages}:|found})
  region=$(/usr/libexec/PlistBuddy -c "Print :CFBundleDevelopmentRegion" "$bundle/Contents/Info.plist" 2>/dev/null)
  if (( $#missing )) || [[ $region != en || -z $languages ]]; then fail "${bundle:t} languages" "missing: ${missing:-none}, development region: $region"
  else pass "${bundle:t} has English and ${#${=languages}} translations"; fi
done
[[ -f $app/Contents/Resources/skills/nokren/SKILL.md ]] && pass "Agent Skill bundled" || fail "Agent Skill bundled" "Resources/skills/nokren missing"

# Native messaging manifests are written per user at launch, never shipped; a bundled one would carry a
# build machine's helper path.
strays=$(print -l "$app"/**/app.nokren.browser.json(N))
[[ -z $strays ]] && pass "no native messaging manifest inside the bundle" || fail "no native messaging manifest inside the bundle" "$strays"

if "$app/Contents/Helpers/nokren" models >/dev/null 2>&1; then pass "bundled CLI runs (nokren models)"; else fail "bundled CLI runs"; fi

print
(( failures == 0 )) && print "verify: no failures" || print "verify: $failures failure(s)"
exit $(( failures > 0 ))
