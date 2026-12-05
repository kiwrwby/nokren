#!/bin/zsh
# Regenerates App/Resources/ThirdPartyNotices.txt from the license files of the code linked into Nokren.
# BSD-3-Clause (libwebp), MIT and Apache-2.0 (argmax-oss-swift) require these notices in a binary
# distribution. Run after changing a dependency version; verify.sh checks the bundle carries the file.
#
#   scripts/release/notices.sh [--check]
set -euo pipefail
repo=${0:A:h:h:h}
cd "$repo"
argmax=$(swift package show-dependencies --format json 2>/dev/null | /usr/bin/python3 -I -c '
import json, sys
def walk(node):
    for dep in node.get("dependencies", []):
        if dep["identity"] == "argmax-oss-swift": print(dep["path"], dep["version"]); sys.exit()
        walk(dep)
walk(json.load(sys.stdin))')
argmax_path=${argmax% *}; argmax_version=${argmax##* }
[[ -f $argmax_path/LICENSE && -f $argmax_path/NOTICES ]] || { echo "argmax-oss-swift checkout not found; run swift package resolve" >&2; exit 1; }
webp_version=$(sed -n 's/.*libwebp](.*) \([0-9.]*\) |.*/\1/p' docs/dependencies.md | head -1)

output=$(mktemp)
{
  print "Third-party software in Nokren\n"
  print "Nokren links the following open-source code. Their license terms are reproduced below.\n"
  print "================================================================================"
  print "libwebp ${webp_version} (WebP encoding and mux), https://github.com/webmproject/libwebp"
  print "================================================================================\n"
  cat Vendored/libwebp/COPYING
  print "\n--- PATENTS ---\n"
  cat Vendored/libwebp/PATENTS
  print "\n================================================================================"
  print "argmax-oss-swift ${argmax_version} (WhisperKit, SpeakerKit, ArgmaxCore), https://github.com/argmaxinc/argmax-oss-swift"
  print "================================================================================\n"
  cat "$argmax_path/LICENSE"
  print "\n--- NOTICES ---\n"
  cat "$argmax_path/NOTICES"
  print "\n================================================================================"
  print "Speaker identification models (downloaded on request, not in this bundle)"
  print "================================================================================\n"
  print "SpeakerKit Core ML models, https://huggingface.co/argmaxinc/speakerkit-coreml"
  print "(commit 556fc52a13327837688f02289457cded017802e9), by Argmax, Inc., licensed under"
  print "CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/). They are Core ML"
  print "conversions of:"
  print -- "- the pyannote segmentation-3.0 model (MIT)"
  print -- "- the WeSpeaker ResNet34 VoxCeleb speaker embedding as packaged by pyannote"
  print "  (CC BY 4.0)"
  print -- "- the VBx PLDA used by pyannote (Apache-2.0)"
  print "Nokren uses them unchanged."
} > "$output"

target=App/Resources/ThirdPartyNotices.txt
if [[ ${1:-} == --check ]]; then
  cmp -s "$output" "$target" && echo "ThirdPartyNotices.txt is current" || { echo "ThirdPartyNotices.txt is stale: run scripts/release/notices.sh" >&2; rm -f "$output"; exit 1; }
  rm -f "$output"
else
  mv "$output" "$target"
  chmod 644 "$target"
  echo "wrote $target"
fi
