#!/bin/zsh
# Kills a real nokren CLI in the middle of its work and checks what the next run cleans up (TemporaryFolder).
#
#   scripts/qa/crash-recovery.sh path/to/nokren
#
# Needs ffmpeg. Everything, Nokren's Application Support and caches included, is in one temporary folder that is removed
# at the end; the exFAT disk image is mounted inside it.
set -uo pipefail
cli=${1:?usage: crash-recovery.sh path/to/nokren}; cli=${cli:A}
root=$(mktemp -d "${TMPDIR:-/tmp}/nokren-crash.XXXXXX"); root=${root:A}
export CFFIXED_USER_HOME=$root/home NOKREN_SUPPORT_FILE=$root/support.json
registry="$root/home/Library/Application Support/Nokren/temporary"
failures=0
mkdir -p $root/home/Library/{Application\ Support,Caches} $root/in

cleanup() {
  pkill -KILL -f "$root/" 2>/dev/null
  [[ -d $root/exfat ]] && hdiutil detach -quiet -force $root/exfat 2>/dev/null
  rm -rf $root
}
trap cleanup EXIT INT TERM

expect() { if eval "$2"; then print "PASS  $1"; else print "FAIL  $1"; failures=$((failures + 1)); fi }
hidden() { print -l $1/.nokren-*(DN) | grep -c . }
records() { print -l "$registry"/*.json(N) | grep -c . }
recover() { $cli models >/dev/null 2>&1 }
wait_hidden() { for _ in {1..200}; do (( $(hidden $1) > 0 )) && return; sleep 0.02; done }

ffmpeg -loglevel error -f lavfi -i testsrc2=size=2560x1440:rate=30 -f lavfi -i sine=440 -t 60 -c:v h264_videotoolbox -b:v 12M -c:a aac $root/in/clip.mp4
ffmpeg -loglevel error -f lavfi -i testsrc2=size=6000x4000 -frames:v 1 $root/in/photo.png
for i in {1..12}; do cp $root/in/photo.png $root/in/photo$i.png; done
before=$(cd $root/in && shasum *)

media=$root/media; mkdir $media
print -n keep > $media/.nokren-11111111-2222-3333-4444-555555555555.mp4
mkdir $media/.nokren-11111111-2222-3333-4444-666666666666; print -n keep > $media/.nokren-11111111-2222-3333-4444-666666666666/mine
$cli video --format webm --to $media $root/in/clip.mp4 >/dev/null 2>&1 & pid=$!
wait_hidden $root/media; for _ in {1..100}; do [[ -s $(print $media/.nokren-*/media.webm(DN)) ]] && break; sleep 0.1; done
kill -KILL $pid; wait $pid 2>/dev/null
child=$(pgrep -f "$media/.nokren-" | head -1)
expect "ffmpeg outlives a killed Nokren" '[[ -n $child ]]'
recover
expect "its folder stays while it writes" '(( $(hidden $media) == 3 && $(records) == 1 ))'
kill -KILL $child; sleep 0.3; recover
expect "its folder goes once it has ended" '(( $(hidden $media) == 2 && $(records) == 0 ))'
expect "files that only look like Nokren's stay" '[[ $(cat $media/.nokren-*.mp4(D)) == keep && $(cat $media/.nokren-*666666666666/mine) == keep ]]'
expect "no finished-looking output" '[[ -z $(print -l $media/*(N)) ]]'

images=$root/images; mkdir $images
for delay in 0.05 0.15 0.3 0.5 0.8; do
  $cli convert --format heic --to $images $root/in/photo*.png >/dev/null 2>&1 & pid=$!
  sleep $delay; kill -KILL $pid 2>/dev/null; wait $pid 2>/dev/null
done
left=$(hidden $images); recover
expect "image batches killed at five points leave nothing ($left folders before)" '(( $(hidden $images) == 0 && $(records) == 0 ))'
broken=0; for file in $images/*.heic(N); do sips -g pixelWidth $file 2>/dev/null | grep -q 'pixelWidth: 6000' || broken=$((broken + 1)); done
expect "every published image is whole ($(print -l $images/*(N) | grep -c .) files)" '(( broken == 0 ))'

hdiutil create -quiet -size 300m -fs ExFAT -volname NKCRASH $root/exfat.dmg
mkdir $root/exfat; hdiutil attach -quiet -nobrowse -mountpoint $root/exfat $root/exfat.dmg
$cli video --format webm --to $root/exfat $root/in/clip.mp4 >/dev/null 2>&1 & pid=$!
wait_hidden $root/exfat; sleep 1; kill -KILL $pid; wait $pid 2>/dev/null; pkill -KILL -f "$root/exfat/.nokren-"; sleep 0.3
hdiutil detach -quiet -force $root/exfat; recover
expect "a record waits for its disconnected volume" '(( $(records) == 1 ))'
hdiutil attach -quiet -nobrowse -mountpoint $root/exfat $root/exfat.dmg; recover
expect "the folder goes when the volume is back" '(( $(hidden $root/exfat) == 0 && $(records) == 0 ))'
$cli convert --format jpeg --to $root/exfat $root/in/photo.png >/dev/null 2>&1; $cli convert --format jpeg --to $root/exfat $root/in/photo.png >/dev/null 2>&1
expect "exFAT: results get free names" '[[ -s $root/exfat/photo.jpg && -s "$root/exfat/photo 2.jpg" ]]'
print "Kirby 138" > $root/page.txt; /usr/sbin/cupsfilter $root/page.txt > $root/page.pdf 2>/dev/null
for _ in 1 2; do $cli doc convert --preset agent --to $root/exfat $root/page.pdf >/dev/null 2>&1; done
expect "exFAT: folders too" '[[ -s "$root/exfat/page Markdown/document.md" && -s "$root/exfat/page Markdown 2/document.md" ]]'

expect "sources are unchanged" '[[ "$(cd $root/in && shasum *)" == "$before" ]]'
print; (( failures == 0 )) && print "crash recovery: no failures" || print "crash recovery: $failures failure(s)"
exit $(( failures > 0 ))
