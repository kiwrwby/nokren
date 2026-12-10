#!/bin/zsh
# Runs a copy of Nokren.app that can't touch the user's own Nokren state, for GUI checks and measurements.
#
#   scripts/qa/isolated-app.sh APP [FILE...]
#
# The copy gets its own bundle identifier (its own UserDefaults domain) and CFFIXED_USER_HOME (Application Support,
# Caches, the bridge socket and browser manifests). FILEs are opened in it once its window is up. Prints
# "pid PID home HOME" and waits; when the app quits or the script is interrupted, the domain, the LaunchServices
# record and the copy are removed. QA_HOME keeps a prepared home (history, models) instead of an empty one;
# QA_LAUNCH=open launches through LaunchServices with the FILEs, like opening them from Finder.
# QA_HEADLESS=1 (Debug builds) launches without a window and logs what the copy receives, for runs without a second display.
# QA_LANG=ru runs the copy in that language, whatever the system uses. QA_RTL=1 also mirrors the layout, as for Arabic or Urdu. QA_PSEUDO=1 doubles every localized string. QA_HIDE_TOOLS=1 hides Homebrew and /usr/local from the app, as on a Mac without developer tools; =ffmpeg hides only ffmpeg.
set -euo pipefail
app=${1:?usage: isolated-app.sh APP [FILE...]}
shift
root=$(mktemp -d "${TMPDIR:-/tmp}/nokren-qa.XXXXXX"); root=${root:A}
id=app.nokren.qa.${root:t:e:l}
home=${QA_HOME:-$root/home}
copy=$root/Nokren.app
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

cleanup() {
  # The app writes its defaults as it quits, and under QA_LAUNCH=open it isn't our child to `wait` for.
  [[ -n ${pid:-} ]] && kill $pid 2>/dev/null || true
  while [[ -n ${pid:-} ]] && kill -0 $pid 2>/dev/null; do sleep 0.1; done
  $lsregister -u $copy 2>/dev/null || true
  pluginkit -r $copy/Contents/PlugIns/NokrenShare.appex 2>/dev/null || true
  defaults delete $id 2>/dev/null || true
  rm -f ~/Library/Preferences/$id.plist
  rm -rf $root
}
trap cleanup EXIT INT TERM

mkdir -p "$home/Library/Application Support" "$home/Library/Caches"
ditto $app $copy
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $id" $copy/Contents/Info.plist
[[ $(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" $copy/Contents/Info.plist) == $id ]]
# Services are found by menu title; "QA …" keeps a test from reaching the user's own Nokren.
for ((i = 0; ; i++)); do
  title=$(/usr/libexec/PlistBuddy -c "Print :NSServices:$i:NSMenuItem:default" $copy/Contents/Info.plist 2>/dev/null) || break
  /usr/libexec/PlistBuddy -c "Set :NSServices:$i:NSMenuItem:default QA $title" $copy/Contents/Info.plist
done
# The Share extension's identifier must extend the app's, and the user's own Nokren registers app.nokren.Nokren.Share.
# "QA Nokren" in the Share menu, like the services' titles. NokrenQABackground (Debug builds) keeps its hand-overs from
# activating the copy.
share=$copy/Contents/PlugIns/NokrenShare.appex
if [[ -d $share ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $id.Share" $share/Contents/Info.plist
  /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName QA Nokren" $share/Contents/Info.plist
  /usr/libexec/PlistBuddy -c "Add :NokrenQABackground bool true" $share/Contents/Info.plist
  codesign -f -s - --preserve-metadata=entitlements $share 2>/dev/null
fi
codesign -f -s - $copy 2>/dev/null
defaults write $id notifiesOnBackground -bool NO
# The per-app language from System Settings › Language & Region, set on the copy's own domain.
[[ -n ${QA_LANG:-} ]] && defaults write $id AppleLanguages -array $QA_LANG
# AppKit mirrors the layout only with AppleTextDirection; AppleLanguages alone (the per-app setting) keeps it left-to-right.
[[ -n ${QA_RTL:-} ]] && defaults write $id AppleTextDirection -bool YES
# Foundation's pseudolocalization: every localized string twice, for room the longest translations would need.
[[ -n ${QA_PSEUDO:-} ]] && defaults write $id NSDoubleLocalizedStrings -bool YES

if [[ ${QA_LAUNCH:-} == open ]]; then
  # Through LaunchServices with the FILEs in the launch event, as a double-click in Finder does.
  # NOKREN_QA_TRAY (Debug builds): colon-separated paths put in the menu bar tray, standing in for a drop on the icon.
  # NOKREN_QA_PRESET (Debug builds): the name of a preset run on those files, standing in for its popover button.
  extra=(); [[ -n ${NOKREN_QA_TRAY:-} ]] && extra=(--env NOKREN_QA_TRAY=$NOKREN_QA_TRAY)
  [[ -n ${NOKREN_QA_PRESET:-} ]] && extra+=(--env "NOKREN_QA_PRESET=$NOKREN_QA_PRESET")
  open -n -g --env CFFIXED_USER_HOME=$home $extra -a $copy "$@"
  for _ in {1..50}; do pid=$(pgrep -f "^$copy/Contents/MacOS/Nokren" | head -1); [[ -n $pid ]] && break; sleep 0.1; done
  echo "pid $pid home $home"
  while kill -0 $pid 2>/dev/null; do sleep 0.5; done
elif [[ -n ${QA_HIDE_TOOLS:-} ]]; then
  # 1: a Mac without Homebrew, everything there and in /usr/local is invisible. ffmpeg: Homebrew without ffmpeg.
  hidden='(subpath "/opt/homebrew") (subpath "/usr/local")'
  [[ $QA_HIDE_TOOLS == ffmpeg ]] && hidden='(regex #"^/(opt/homebrew|usr/local)/bin/ff(mpeg|probe)$")'
  CFFIXED_USER_HOME=$home PATH=/usr/bin:/bin sandbox-exec -p "(version 1)(allow default)(deny file-read* $hidden)" \
    $copy/Contents/MacOS/Nokren -ApplePersistenceIgnoreState YES >/dev/null 2>$root/stderr.log &
  pid=$!
  echo "pid $pid home $home"
  wait $pid
else
  extra=(); [[ -n ${QA_HEADLESS:-} ]] && { extra=(--background); export NOKREN_QA_HEADLESS=1; }
  CFFIXED_USER_HOME=$home $copy/Contents/MacOS/Nokren $extra -ApplePersistenceIgnoreState YES >/dev/null 2>$root/stderr.log &
  pid=$!
  echo "pid $pid home $home"
  (( $# )) && { sleep 2; open -g -a $copy "$@"; }
  wait $pid
fi
