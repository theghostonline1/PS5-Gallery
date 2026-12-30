#!/bin/bash
# Uses the real Mac app the way a person would, against the made-up PS5, and photographs its window.
#   EXTRA="-Xswiftc -DDRIVE" ARCHS=$(uname -m) OUT=drive ./build-app.sh; tools/window-test.sh STANDIN "drive/PS5 Gallery.app" SHOTS
set -u; root=$1 app=$2 out=$3; cd "$(dirname "$0")/.."; mkdir -p "$out"; home=$(mktemp -d); trap 'kill $ps5 2>/dev/null; rm -rf "$home"' EXIT
python3 -I tools/fake_ps5.py "$root" --port 2199 --log >"$home/ps5.log" & ps5=$!
sleep 0.6
{ cat <<EOF
size 1240 800
wait 4
state
snap $out/1-grid.png
search harbour
wait 0.5
state
search
pick 0 2
services
menu 1
menubar
format standard
do save
wait 6
can
snap $out/2-saved.png
pergame on
format small
pick 7
do save
wait ${SLOW:-25}
state
format original
do save
wait 2
pick 0
services
key 49
wait 2
snap $out/3-photo.png
key 53
openfirst webm
wait 7
snap $out/4-clip.png
key 53
update
wait 0.5
snap $out/5-update.png
settings
wait 1
wins $out/6-settings.png
dark on
wait 0.5
snap $out/7-dark.png
wait 0.3
quit
EOF
sleep 2; } | DRIVE_HOSTS=127.0.0.1 PS5GALLERY_HOME="$home/h" PS5GALLERY_DOWNLOADS="$home/saved" "$app/Contents/MacOS/PS5Gallery" -ps5 127.0.0.1:2199 -shareFormat hdr -perGame NO 2>"$home/err"
(cd "$home/saved" 2>/dev/null && find . -type f -exec stat -f "%z %N" {} \;)
grep -E "CONCURRENT|WRITE" "$home/ps5.log"; grep -iE "error|exception" "$home/err" | head -5
