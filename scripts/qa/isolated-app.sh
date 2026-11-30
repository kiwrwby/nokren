#!/bin/zsh
# Runs a copy of Nokren.app that can't touch the user's own Nokren state, for GUI checks and measurements.
#
#   scripts/qa/isolated-app.sh APP [FILE...]
#
# The copy gets its own bundle identifier (its own UserDefaults domain) and CFFIXED_USER_HOME (Application Support,
# Caches, the bridge socket and browser manifests). FILEs are opened in it once its window is up. Prints
# "pid PID home HOME" and waits; when the app quits or the script is interrupted, the domain, the LaunchServices
# record and the copy are removed. QA_HOME keeps a prepared home (history, models) instead of an empty one.
set -euo pipefail
app=${1:?usage: isolated-app.sh APP [FILE...]}
shift
root=$(mktemp -d "${TMPDIR:-/tmp}/nokren-qa.XXXXXX")
id=app.nokren.qa.${root:t:e:l}
home=${QA_HOME:-$root/home}
copy=$root/Nokren.app
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

cleanup() {
  [[ -n ${pid:-} ]] && kill $pid 2>/dev/null && wait $pid 2>/dev/null
  $lsregister -u $copy 2>/dev/null || true
  defaults delete $id 2>/dev/null || true
  rm -f ~/Library/Preferences/$id.plist
  rm -rf $root
}
trap cleanup EXIT INT TERM

mkdir -p "$home/Library/Application Support" "$home/Library/Caches"
ditto $app $copy
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $id" $copy/Contents/Info.plist
[[ $(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" $copy/Contents/Info.plist) == $id ]]
codesign -f -s - $copy 2>/dev/null
defaults write $id notifiesOnBackground -bool NO

CFFIXED_USER_HOME=$home $copy/Contents/MacOS/Nokren -ApplePersistenceIgnoreState YES >/dev/null 2>$root/stderr.log &
pid=$!
echo "pid $pid home $home"
(( $# )) && { sleep 2; open -g -a $copy "$@"; }
wait $pid
