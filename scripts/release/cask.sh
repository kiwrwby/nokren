#!/bin/zsh
# Prints the Homebrew cask for a built release, for the custom tap (a repository named homebrew-<tap>, file
# Casks/nokren.rb). Reads the version and the DMG's SHA-256 from build/release, so run it after build.sh, on the
# same files that are uploaded to the GitHub release. Publishes nothing.
#
#   scripts/release/cask.sh [OWNER/REPO]     default: the owner/name of the origin remote
#
# The build is signed ad hoc and not notarized, so the cask says how to open it the first time. It never removes
# the quarantine attribute and never tells the user to: Gatekeeper's own Open Anyway is the way past it.
set -euo pipefail
repo=${0:A:h:h:h}
cd "$repo"
github=${1:-$(git remote get-url origin | sed -E 's#^(https://github.com/|git@github.com:)##; s#\.git$##')}
[[ $github == */* ]] || { echo "usage: cask.sh OWNER/REPO" >&2; exit 2; }
out=build/release
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$out/Nokren.app/Contents/Info.plist")
dmg=$out/Nokren-$version.dmg
[[ -f $dmg ]] || { echo "$dmg not found; run scripts/release/build.sh" >&2; exit 1; }
sha=$(shasum -a 256 "$dmg" | cut -d' ' -f1)
grep -q "$sha  ${dmg:t}" "$out/Nokren-$version.sha256" || { echo "$dmg doesn't match Nokren-$version.sha256" >&2; exit 1; }

cat <<CASK
cask "nokren" do
  version "$version"
  sha256 "$sha"

  url "https://github.com/$github/releases/download/v#{version}/Nokren-#{version}.dmg"
  name "Nokren"
  desc "Convert, download, transcribe and read files on-device"
  homepage "https://github.com/$github"

  depends_on macos: :tahoe

  app "Nokren.app"
  binary "#{appdir}/Nokren.app/Contents/Helpers/nokren"

  zap trash: [
    "~/Library/Application Support/*/*/NativeMessagingHosts/app.nokren.browser.json",
    "~/Library/Application Support/*/NativeMessagingHosts/app.nokren.browser.json",
    "~/Library/Application Support/Nokren",
    "~/Library/Caches/Nokren",
    "~/Library/Preferences/app.nokren.Nokren.plist",
  ]

  caveats <<~EOS
    Nokren is signed ad hoc and not notarized by Apple. macOS blocks the first launch:
    open System Settings › Privacy & Security and click Open Anyway next to Nokren.

    Uninstalling with --zap also deletes downloaded transcription models and the job history.
  EOS
end
CASK
